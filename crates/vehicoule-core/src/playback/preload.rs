//! Early debounced background pre-resolver for the next track in the queue.

use std::time::Duration;

use tokio::sync::mpsc;
use tokio::task::JoinHandle;
use vehicoule_egress::CallCancel;

use super::resolver::{ResolveContext, resolve_item};
use crate::model::{MediaId, MediaItem};

/// Manages the single in-flight debounced pre-resolve task and its generation fencing.
#[derive(Default)]
pub(crate) struct PreResolver {
    generation: u64,
    task: Option<JoinHandle<()>>,
    cancel: Option<CallCancel>,
    pre_resolved_next: bool,
}

impl PreResolver {
    pub(crate) fn new() -> Self {
        Self::default()
    }

    pub(crate) fn is_pre_resolved(&self) -> bool {
        self.pre_resolved_next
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
        done_tx: mpsc::Sender<(u64, MediaId)>,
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
            if resolve_item(&ctx, &next_item, cancel).await.is_ok() {
                let _ = done_tx.try_send((pre_gen, next_item.id));
            }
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
        self.pre_resolved_next = false;
    }

    /// Marks the next track as pre-resolved iff `pre_gen` matches the active generation and
    /// `resolved_media_id` still matches the expected next track.
    pub(crate) fn mark_completed(
        &mut self,
        pre_gen: u64,
        expected_next: Option<&MediaId>,
        resolved_media_id: &MediaId,
    ) -> bool {
        if pre_gen != self.generation || expected_next != Some(resolved_media_id) {
            return false;
        }
        self.pre_resolved_next = true;
        true
    }
}
