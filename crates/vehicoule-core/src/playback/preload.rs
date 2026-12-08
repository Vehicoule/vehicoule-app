//! Early debounced background pre-resolver for the next track in the queue.

use std::time::Duration;

use tokio::sync::mpsc;
use tokio::task::JoinHandle;
use vehicoule_egress::{CallCancel, GrantToken};

use super::resolver::{ResolveContext, ResolvedTarget, resolve_item};
use crate::model::{MediaId, MediaItem};

pub(super) enum PreResolvedSource {
    Local,
    Remote(GrantToken),
}

impl PreResolvedSource {
    fn is_revoked(&self) -> bool {
        matches!(self, Self::Remote(grant) if grant.is_revoked())
    }
}

pub(super) struct PreResolveCompletion {
    pub generation: u64,
    pub media_id: MediaId,
    pub source: PreResolvedSource,
}

/// Manages the single in-flight debounced pre-resolve task and its generation fencing.
#[derive(Default)]
pub(crate) struct PreResolver {
    generation: u64,
    task: Option<JoinHandle<()>>,
    cancel: Option<CallCancel>,
    pre_resolved_next: Option<PreResolvedSource>,
}

impl PreResolver {
    pub(crate) fn new() -> Self {
        Self::default()
    }

    pub(crate) fn is_pre_resolved(&self) -> bool {
        self.pre_resolved_next.is_some() && !self.has_revoked_resolution()
    }

    pub(super) fn has_revoked_resolution(&self) -> bool {
        self.pre_resolved_next
            .as_ref()
            .is_some_and(PreResolvedSource::is_revoked)
    }

    #[cfg(test)]
    pub(crate) fn generation(&self) -> u64 {
        self.generation
    }

    /// Cancels any previous pre-resolve task and schedules a debounced resolution for `next_item`.
    pub(crate) fn schedule(
        &mut self,
        next_item: MediaItem,
        debounce: Duration,
        ctx: ResolveContext,
        done_tx: mpsc::Sender<PreResolveCompletion>,
    ) {
        self.cancel();
        self.generation = self.generation.wrapping_add(1);
        let pre_gen = self.generation;
        let cancel = CallCancel::new();
        self.cancel = Some(cancel.clone());

        self.task = Some(tokio::spawn(async move {
            tokio::select! {
                _ = cancel.cancelled() => return,
                _ = tokio::time::sleep(debounce) => {}
            }
            if cancel.is_cancelled() {
                return;
            }
            let source = match resolve_item(&ctx, &next_item, cancel).await {
                Ok(ResolvedTarget::LocalFile { .. }) => PreResolvedSource::Local,
                Ok(ResolvedTarget::Remote { grant, .. }) => PreResolvedSource::Remote(grant),
                Err(_) => return,
            };
            let _ = done_tx.try_send(PreResolveCompletion {
                generation: pre_gen,
                media_id: next_item.id,
                source,
            });
        }));
    }

    /// Bumps generation, cancels in-flight egress work, aborts the task, and clears readiness.
    pub(crate) fn cancel(&mut self) {
        self.generation = self.generation.wrapping_add(1);
        if let Some(cancel) = self.cancel.take() {
            cancel.cancel();
        }
        if let Some(handle) = self.task.take() {
            handle.abort();
        }
        self.pre_resolved_next = None;
    }

    /// Marks the next track as pre-resolved iff `pre_gen` matches the active generation and
    /// `resolved_media_id` still matches the expected next track.
    pub(crate) fn mark_completed(
        &mut self,
        completion: PreResolveCompletion,
        expected_next: Option<&MediaId>,
    ) -> bool {
        if completion.generation != self.generation
            || expected_next != Some(&completion.media_id)
            || completion.source.is_revoked()
        {
            return false;
        }
        self.pre_resolved_next = Some(completion.source);
        true
    }
}
