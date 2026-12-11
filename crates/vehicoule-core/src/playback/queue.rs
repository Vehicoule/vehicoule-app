//! Pure queue state machine: effective playback ordering, stable per-entry IDs,
//! non-destructive Fisher-Yates shuffle, repeat modes, and index/entry updates.

use std::collections::{HashMap, HashSet};

use uuid::Uuid;

use crate::model::{MediaId, MediaItem, RepeatMode, SessionQueue, SessionQueueEntry};
use crate::snapshots::{QueueEntry, QueueSnapshot};

/// Outcome of removing an item from [`PlaybackQueue`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum RemoveOutcome {
    OutOfBounds,
    UnchangedCurrent,
    CurrentRemovedEmpty,
    CurrentRemovedLoadNext(usize),
}

struct QueueSlot {
    entry_id: u64,
    item: MediaItem,
}

/// Owned playback queue storing entries in **effective playback order** (matching what
/// [`QueueSnapshot`] exposes), with stable per-entry IDs and reversible shuffle ordering.
///
/// Mutations while shuffle is active (`enqueue_next`, `enqueue_end`, `remove_at`, `move_item`,
/// and their entry-ID counterparts) operate directly on the effective playback order without
/// reshuffling remaining tracks.
#[derive(Default)]
pub(crate) struct PlaybackQueue {
    slots: Vec<QueueSlot>,
    unshuffled_order: Vec<u64>,
    current_pos: Option<usize>,
    repeat_mode: RepeatMode,
    shuffle: bool,
    next_entry_id: u64,
    revision: u64,
}

impl PlaybackQueue {
    pub(crate) fn new() -> Self {
        Self::default()
    }

    pub(crate) fn restore(
        session: &SessionQueue,
        mut lookup: impl FnMut(&MediaId) -> Option<MediaItem>,
    ) -> Self {
        let mut slots = Vec::new();
        let mut entry_ids = HashSet::new();
        for entry in &session.entries {
            if entry.entry_id != 0
                && let Some(item) = lookup(&entry.media_id)
                && entry_ids.insert(entry.entry_id)
            {
                slots.push(QueueSlot {
                    entry_id: entry.entry_id,
                    item,
                });
            }
        }
        let current_pos = session
            .current_entry_id
            .and_then(|id| slots.iter().position(|slot| slot.entry_id == id));
        let next_entry_id = entry_ids
            .iter()
            .copied()
            .max()
            .unwrap_or(0)
            .max(session.next_entry_id);
        let unshuffled_order = if session.shuffle {
            session
                .unshuffled_order
                .iter()
                .copied()
                .filter(|id| entry_ids.remove(id))
                .collect()
        } else {
            Vec::new()
        };
        Self {
            slots,
            unshuffled_order,
            current_pos,
            repeat_mode: session.repeat_mode,
            shuffle: session.shuffle,
            next_entry_id,
            revision: 0,
        }
    }

    pub(crate) fn session_queue(&self) -> SessionQueue {
        SessionQueue {
            entries: self
                .slots
                .iter()
                .map(|slot| SessionQueueEntry {
                    entry_id: slot.entry_id,
                    media_id: slot.item.id.clone(),
                })
                .collect(),
            unshuffled_order: self.unshuffled_order.clone(),
            current_entry_id: self.current_entry_id(),
            repeat_mode: self.repeat_mode,
            shuffle: self.shuffle,
            next_entry_id: self.next_entry_id,
        }
    }

    pub(crate) fn revision(&self) -> u64 {
        self.revision
    }

    fn mark_changed(&mut self) {
        self.revision = self.revision.wrapping_add(1);
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.slots.is_empty()
    }

    pub(crate) fn contains_media(&self, id: &MediaId) -> bool {
        self.slots.iter().any(|slot| &slot.item.id == id)
    }

    pub(crate) fn len(&self) -> usize {
        self.slots.len()
    }

    pub(crate) fn current_index(&self) -> Option<usize> {
        self.current_pos
    }

    pub(crate) fn set_current_index(&mut self, index: Option<usize>) {
        let index = index.filter(|&i| i < self.slots.len());
        if self.current_pos != index {
            self.current_pos = index;
            self.mark_changed();
        }
    }

    pub(crate) fn current_entry_id(&self) -> Option<u64> {
        self.current_pos
            .and_then(|idx| self.slots.get(idx))
            .map(|slot| slot.entry_id)
    }

    pub(crate) fn entry_id_at(&self, index: usize) -> Option<u64> {
        self.slots.get(index).map(|slot| slot.entry_id)
    }

    pub(crate) fn position_of(&self, entry_id: u64) -> Option<usize> {
        self.slots.iter().position(|slot| slot.entry_id == entry_id)
    }

    pub(crate) fn repeat_mode(&self) -> RepeatMode {
        self.repeat_mode
    }

    pub(crate) fn shuffle(&self) -> bool {
        self.shuffle
    }

    pub(crate) fn get(&self, index: usize) -> Option<&MediaItem> {
        self.slots.get(index).map(|slot| &slot.item)
    }

    pub(crate) fn current_item(&self) -> Option<&MediaItem> {
        self.current_pos
            .and_then(|idx| self.slots.get(idx))
            .map(|slot| &slot.item)
    }

    fn alloc_entry_id(&mut self) -> u64 {
        self.next_entry_id = self.next_entry_id.wrapping_add(1);
        if self.next_entry_id == 0 {
            self.next_entry_id = 1;
        }
        self.next_entry_id
    }

    /// Replaces the entire queue and returns the effective start index if non-empty.
    pub(crate) fn replace(&mut self, items: Vec<MediaItem>, start_index: usize) -> Option<usize> {
        self.mark_changed();
        self.slots.clear();
        self.unshuffled_order.clear();
        if items.is_empty() {
            self.current_pos = None;
            return None;
        }
        for item in items {
            let entry_id = self.alloc_entry_id();
            self.slots.push(QueueSlot { entry_id, item });
        }
        let clamped = start_index.min(self.slots.len() - 1);
        if self.shuffle {
            self.unshuffled_order = self.slots.iter().map(|slot| slot.entry_id).collect();
            self.shuffle_in_place(Some(clamped));
            Some(0)
        } else {
            Some(clamped)
        }
    }

    /// Inserts `item` immediately after the current track (or at index 0 when idle),
    /// playing next even when shuffle is active without reshuffling remaining tracks.
    pub(crate) fn enqueue_next(&mut self, item: MediaItem) -> u64 {
        self.mark_changed();
        let entry_id = self.alloc_entry_id();
        let cur_entry_id = self.current_entry_id();
        let insert_pos = self
            .current_pos
            .map_or(0, |i| (i + 1).min(self.slots.len()));
        self.slots.insert(insert_pos, QueueSlot { entry_id, item });
        if self.shuffle {
            let unshuffled_insert = cur_entry_id
                .and_then(|cid| self.unshuffled_order.iter().position(|&id| id == cid))
                .map_or(0, |i| (i + 1).min(self.unshuffled_order.len()));
            self.unshuffled_order.insert(unshuffled_insert, entry_id);
        }
        entry_id
    }

    /// Appends `item` to the end of the effective queue without reshuffling remaining tracks.
    pub(crate) fn enqueue_end(&mut self, item: MediaItem) -> u64 {
        self.mark_changed();
        let entry_id = self.alloc_entry_id();
        self.slots.push(QueueSlot { entry_id, item });
        if self.shuffle {
            self.unshuffled_order.push(entry_id);
        }
        entry_id
    }

    /// Removes the item at effective `index`, updating `current_pos` without reshuffling.
    pub(crate) fn remove_at(&mut self, index: usize) -> RemoveOutcome {
        if index >= self.slots.len() {
            return RemoveOutcome::OutOfBounds;
        }
        self.mark_changed();
        let removed = self.slots.remove(index);
        if self.shuffle {
            self.unshuffled_order.retain(|&id| id != removed.entry_id);
        }
        match self.current_pos {
            Some(cur) if index < cur => {
                self.current_pos = Some(cur - 1);
                RemoveOutcome::UnchangedCurrent
            }
            Some(cur) if index == cur => {
                if self.slots.is_empty() {
                    self.unshuffled_order.clear();
                    self.current_pos = None;
                    RemoveOutcome::CurrentRemovedEmpty
                } else {
                    let next = cur.min(self.slots.len() - 1);
                    self.current_pos = Some(next);
                    RemoveOutcome::CurrentRemovedLoadNext(next)
                }
            }
            _ => RemoveOutcome::UnchangedCurrent,
        }
    }

    /// Removes the queue slot identified by `entry_id` (no-op if no longer present).
    pub(crate) fn remove_entry(&mut self, entry_id: u64) -> RemoveOutcome {
        match self.position_of(entry_id) {
            Some(pos) => self.remove_at(pos),
            None => RemoveOutcome::OutOfBounds,
        }
    }

    /// Moves an item from effective index `from` to `to`, keeping `current_pos` pointing at the
    /// same track and without reshuffling remaining tracks.
    pub(crate) fn move_item(&mut self, from: usize, to: usize) -> bool {
        if from >= self.slots.len() || to >= self.slots.len() || from == to {
            return false;
        }
        self.mark_changed();
        let slot = self.slots.remove(from);
        self.slots.insert(to, slot);
        if let Some(cur) = self.current_pos {
            self.current_pos = Some(if cur == from {
                to
            } else if from < cur && to >= cur {
                cur - 1
            } else if from > cur && to <= cur {
                cur + 1
            } else {
                cur
            });
        }
        true
    }

    /// Moves the queue slot identified by `entry_id` to effective index `to` (clamped).
    pub(crate) fn move_entry(&mut self, entry_id: u64, to: usize) -> bool {
        let Some(from) = self.position_of(entry_id) else {
            return false;
        };
        if self.slots.is_empty() {
            return false;
        }
        self.move_item(from, to.min(self.slots.len() - 1))
    }

    pub(crate) fn clear(&mut self) {
        self.mark_changed();
        self.slots.clear();
        self.unshuffled_order.clear();
        self.current_pos = None;
    }

    pub(crate) fn set_repeat_mode(&mut self, mode: RepeatMode) {
        if self.repeat_mode != mode {
            self.repeat_mode = mode;
            self.mark_changed();
        }
    }

    pub(crate) fn toggle_shuffle(&mut self) {
        self.mark_changed();
        self.shuffle = !self.shuffle;
        if self.shuffle {
            self.unshuffled_order = self.slots.iter().map(|slot| slot.entry_id).collect();
            let anchor = self.current_pos.filter(|&i| i < self.slots.len());
            self.shuffle_in_place(anchor);
            if anchor.is_some() {
                self.current_pos = Some(0);
            }
        } else {
            let cur_id = self.current_entry_id();
            let mut by_id: HashMap<u64, QueueSlot> = self
                .slots
                .drain(..)
                .map(|slot| (slot.entry_id, slot))
                .collect();
            for id in self.unshuffled_order.drain(..) {
                if let Some(slot) = by_id.remove(&id) {
                    self.slots.push(slot);
                }
            }
            if !by_id.is_empty() {
                let mut rest: Vec<_> = by_id.into_values().collect();
                rest.sort_by_key(|slot| slot.entry_id);
                self.slots.extend(rest);
            }
            self.current_pos = cur_id.and_then(|id| self.position_of(id));
        }
    }

    /// Shuffles `self.slots` in place via Fisher-Yates using UUIDv4 OS entropy, anchoring
    /// `anchor` (when present) at index `0`.
    fn shuffle_in_place(&mut self, anchor: Option<usize>) {
        let len = self.slots.len();
        if len <= 1 {
            return;
        }
        let start = if let Some(a) = anchor
            && a < len
        {
            if a != 0 {
                let anchored = self.slots.remove(a);
                self.slots.insert(0, anchored);
            }
            1
        } else {
            0
        };
        let slice = &mut self.slots[start..];
        for i in (1..slice.len()).rev() {
            let bytes = *Uuid::new_v4().as_bytes();
            let rnd = u64::from_le_bytes(bytes[..8].try_into().unwrap()) as usize;
            slice.swap(i, rnd % (i + 1));
        }
    }

    pub(crate) fn next_index(&self) -> Option<usize> {
        let cur = self.current_pos?;
        if self.slots.is_empty() {
            return None;
        }
        if cur + 1 < self.slots.len() {
            Some(cur + 1)
        } else if self.repeat_mode == RepeatMode::All {
            Some(0)
        } else {
            None
        }
    }

    pub(crate) fn prev_index(&self) -> Option<usize> {
        let cur = self.current_pos?;
        if self.slots.is_empty() {
            return None;
        }
        if cur > 0 {
            Some(cur - 1)
        } else if self.repeat_mode == RepeatMode::All {
            Some(self.slots.len() - 1)
        } else {
            None
        }
    }

    pub(crate) fn to_snapshot(&self, pre_resolved_next: bool) -> QueueSnapshot {
        QueueSnapshot {
            entries: self
                .slots
                .iter()
                .map(|slot| QueueEntry::from_item(slot.entry_id, &slot.item))
                .collect(),
            current_index: self.current_pos,
            current_entry_id: self.current_entry_id(),
            pre_resolved_next,
            version: 0,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{MediaId, MediaKind, Universe};

    fn dummy_item(title: &str) -> MediaItem {
        MediaItem {
            id: MediaId::new(),
            universe: Universe::Music,
            kind: MediaKind::Track,
            title: title.into(),
            subtitle: None,
            artists: vec!["Artist".into()],
            album: None,
            album_id: None,
            track_number: None,
            disc_number: None,
            duration_ms: Some(180_000),
            isrc: None,
            artwork_url: None,
            artwork_plugin_id: None,
            explicit: false,
            liked: false,
            liked_at_ms: None,
            created_at_ms: 1,
            updated_at_ms: 1,
        }
    }

    #[test]
    fn move_and_remove_preserve_current_track_identity() {
        let mut q = PlaybackQueue::new();
        let items: Vec<_> = ["A", "B", "C", "D"].into_iter().map(dummy_item).collect();
        let id_b = items[1].id.clone();
        assert_eq!(q.replace(items, 1), Some(1));
        q.set_current_index(Some(1));

        // Move item after current to before current -> current_index shifts +1.
        assert!(q.move_item(3, 0));
        assert_eq!(q.current_index(), Some(2));
        assert_eq!(q.current_item().unwrap().id, id_b);

        // Remove item before current -> current_index shifts -1.
        assert_eq!(q.remove_at(0), RemoveOutcome::UnchangedCurrent);
        assert_eq!(q.current_index(), Some(1));
        assert_eq!(q.current_item().unwrap().id, id_b);

        // Removing current track asks coordinator to load the next clamped slot.
        assert_eq!(q.remove_at(1), RemoveOutcome::CurrentRemovedLoadNext(1));
    }

    #[test]
    fn shuffle_cycle_visits_every_track_once() {
        let mut q = PlaybackQueue::new();
        let items: Vec<_> = (0..6).map(|i| dummy_item(&format!("T{i}"))).collect();
        let orig_ids: Vec<_> = items.iter().map(|i| i.id.clone()).collect();
        assert_eq!(q.replace(items, 0), Some(0));
        q.set_current_index(Some(0));
        q.toggle_shuffle();

        let snap = q.to_snapshot(false);
        assert_eq!(snap.current_index, Some(0));
        assert_eq!(snap.entries[0].media_id, orig_ids[0]);

        let mut visited_media = vec![q.current_item().unwrap().id.clone()];
        while let Some(next) = q.next_index() {
            q.set_current_index(Some(next));
            visited_media.push(q.current_item().unwrap().id.clone());
        }
        assert_eq!(visited_media.len(), 6);
        for id in &orig_ids {
            assert!(visited_media.contains(id));
        }
    }

    #[test]
    fn shuffle_mutations_do_not_reshuffle_and_enqueue_next_plays_immediately() {
        let mut q = PlaybackQueue::new();
        let items: Vec<_> = (0..8).map(|i| dummy_item(&format!("T{i}"))).collect();
        let anchor_id = items[2].id.clone();
        assert_eq!(q.replace(items, 2), Some(2));
        q.set_current_index(Some(2));
        q.toggle_shuffle();

        let snap_initial = q.to_snapshot(false);
        assert_eq!(snap_initial.current_index, Some(0));
        assert_eq!(snap_initial.entries[0].media_id, anchor_id);
        let tail_before: Vec<u64> = snap_initial.entries[1..]
            .iter()
            .map(|e| e.entry_id)
            .collect();

        // enqueue_next inserts immediately after current without reshuffling the tail.
        let urgent = dummy_item("Urgent");
        let urgent_media = urgent.id.clone();
        let urgent_entry_id = q.enqueue_next(urgent);
        let snap_after_next = q.to_snapshot(false);
        assert_eq!(q.next_index(), Some(1));
        assert_eq!(snap_after_next.entries[1].entry_id, urgent_entry_id);
        assert_eq!(snap_after_next.entries[1].media_id, urgent_media);
        let tail_after_next: Vec<u64> = snap_after_next.entries[2..]
            .iter()
            .map(|e| e.entry_id)
            .collect();
        assert_eq!(tail_after_next, tail_before);

        // enqueue_end appends at the end without reshuffling anything before it.
        let later = dummy_item("Later");
        let later_entry_id = q.enqueue_end(later);
        let snap_after_end = q.to_snapshot(false);
        assert_eq!(
            snap_after_end.entries.last().unwrap().entry_id,
            later_entry_id
        );
        assert_eq!(
            snap_after_end.entries[2..snap_after_end.entries.len() - 1]
                .iter()
                .map(|e| e.entry_id)
                .collect::<Vec<_>>(),
            tail_before
        );

        // move_entry moves an entry to an exact effective slot without reshuffling peers.
        let moved_id = tail_before[3];
        let moved_title = snap_initial
            .entries
            .iter()
            .find(|e| e.entry_id == moved_id)
            .unwrap()
            .title
            .clone();
        assert!(q.move_entry(moved_id, 2));
        let snap_after_move = q.to_snapshot(false);
        assert_eq!(snap_after_move.entries[2].entry_id, moved_id);
        assert_eq!(snap_after_move.entries[1].entry_id, urgent_entry_id);

        // remove_entry removes only that entry without reshuffling remaining slots.
        let expected_remaining: Vec<u64> = snap_after_move
            .entries
            .iter()
            .map(|e| e.entry_id)
            .filter(|&id| id != moved_id)
            .collect();
        assert_eq!(q.remove_entry(moved_id), RemoveOutcome::UnchangedCurrent);
        let snap_after_remove = q.to_snapshot(false);
        assert_eq!(
            snap_after_remove
                .entries
                .iter()
                .map(|e| e.entry_id)
                .collect::<Vec<_>>(),
            expected_remaining
        );

        // Turning shuffle off restores original unshuffled order (minus the removed track)
        // and keeps the current track active.
        q.toggle_shuffle();
        assert_eq!(q.current_item().unwrap().id, anchor_id);
        let unshuffled = q.to_snapshot(false);
        let expected_titles: Vec<String> = [
            "T0", "T1", "T2", "Urgent", "T3", "T4", "T5", "T6", "T7", "Later",
        ]
        .into_iter()
        .filter(|&t| t != moved_title)
        .map(String::from)
        .collect();
        let actual_titles: Vec<String> =
            unshuffled.entries.iter().map(|e| e.title.clone()).collect();
        assert_eq!(actual_titles, expected_titles);
        assert_eq!(
            unshuffled.entries[unshuffled.current_index.unwrap()].media_id,
            anchor_id
        );
    }

    #[test]
    fn duplicate_media_items_receive_distinct_stable_entry_ids() {
        let mut q = PlaybackQueue::new();
        let track = dummy_item("Same Track");
        q.replace(vec![track.clone(), track.clone()], 0);
        q.set_current_index(Some(0));

        let snap = q.to_snapshot(false);
        assert_eq!(snap.entries.len(), 2);
        assert_eq!(snap.entries[0].media_id, snap.entries[1].media_id);
        assert_ne!(snap.entries[0].entry_id, snap.entries[1].entry_id);

        // Removing the second duplicate by entry_id keeps the first (current) untouched.
        assert_eq!(
            q.remove_entry(snap.entries[1].entry_id),
            RemoveOutcome::UnchangedCurrent
        );
        let after = q.to_snapshot(false);
        assert_eq!(after.entries.len(), 1);
        assert_eq!(after.entries[0].entry_id, snap.entries[0].entry_id);
    }

    #[test]
    fn removing_last_current_slot_keeps_current_pos_in_bounds() {
        let mut q = PlaybackQueue::new();
        let a = dummy_item("A");
        let b = dummy_item("B");
        q.replace(vec![a.clone(), b.clone()], 1);
        q.set_current_index(Some(1));

        // Removing the tail slot when it is current must immediately clamp `current_pos`
        // to the remaining valid index so `current_item()` / `to_snapshot()` never see OOB.
        assert_eq!(q.remove_at(1), RemoveOutcome::CurrentRemovedLoadNext(0));
        assert_eq!(q.current_index(), Some(0));
        assert_eq!(q.current_item().map(|i| i.id.clone()), Some(a.id.clone()));
        let snap = q.to_snapshot(false);
        assert_eq!(snap.current_index, Some(0));
        assert_eq!(snap.current_entry_id, Some(snap.entries[0].entry_id));
    }
}
