//! Pure queue state machine: ordering, Fisher-Yates shuffle, repeat modes, and index updates.

use uuid::Uuid;

use crate::model::{MediaItem, RepeatMode};
use crate::snapshots::{QueueEntry, QueueSnapshot};

/// Outcome of removing an item from [`PlaybackQueue`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum RemoveOutcome {
    OutOfBounds,
    UnchangedCurrent,
    CurrentRemovedEmpty,
    CurrentRemovedLoadNext(usize),
}

/// Owned playback queue with deterministic index tracking across mutations, repeat, and shuffle.
#[derive(Default)]
pub(crate) struct PlaybackQueue {
    items: Vec<MediaItem>,
    shuffle_order: Vec<usize>,
    current_index: Option<usize>,
    repeat_mode: RepeatMode,
    shuffle: bool,
}

impl PlaybackQueue {
    pub(crate) fn new() -> Self {
        Self::default()
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.items.is_empty()
    }

    pub(crate) fn len(&self) -> usize {
        self.items.len()
    }

    pub(crate) fn current_index(&self) -> Option<usize> {
        self.current_index
    }

    pub(crate) fn set_current_index(&mut self, index: Option<usize>) {
        self.current_index = index;
    }

    pub(crate) fn repeat_mode(&self) -> RepeatMode {
        self.repeat_mode
    }

    pub(crate) fn shuffle(&self) -> bool {
        self.shuffle
    }

    pub(crate) fn get(&self, index: usize) -> Option<&MediaItem> {
        self.items.get(index)
    }

    pub(crate) fn current_item(&self) -> Option<&MediaItem> {
        self.current_index.and_then(|idx| self.items.get(idx))
    }

    /// Replaces the entire queue and returns the clamped `start_index` if non-empty.
    pub(crate) fn replace(&mut self, items: Vec<MediaItem>, start_index: usize) -> Option<usize> {
        self.items = items;
        if self.items.is_empty() {
            self.shuffle_order.clear();
            self.current_index = None;
            None
        } else {
            let idx = start_index.min(self.items.len() - 1);
            self.rebuild_shuffle_order(Some(idx));
            Some(idx)
        }
    }

    /// Inserts `item` immediately after the current track (or at index 0 when idle).
    pub(crate) fn enqueue_next(&mut self, item: MediaItem) {
        let insert_pos = self
            .current_index
            .map_or(0, |i| (i + 1).min(self.items.len()));
        self.items.insert(insert_pos, item);
        self.rebuild_shuffle_order(self.current_index);
    }

    /// Appends `item` to the end of the queue.
    pub(crate) fn enqueue_end(&mut self, item: MediaItem) {
        self.items.push(item);
        self.rebuild_shuffle_order(self.current_index);
    }

    /// Removes the item at `index`, updating `current_index` and `shuffle_order`.
    pub(crate) fn remove_at(&mut self, index: usize) -> RemoveOutcome {
        if index >= self.items.len() {
            return RemoveOutcome::OutOfBounds;
        }
        self.items.remove(index);
        match self.current_index {
            Some(cur) if index < cur => {
                self.current_index = Some(cur - 1);
                self.rebuild_shuffle_order(self.current_index);
                RemoveOutcome::UnchangedCurrent
            }
            Some(cur) if index == cur => {
                if self.items.is_empty() {
                    self.shuffle_order.clear();
                    self.current_index = None;
                    RemoveOutcome::CurrentRemovedEmpty
                } else {
                    let next = cur.min(self.items.len() - 1);
                    self.rebuild_shuffle_order(Some(next));
                    RemoveOutcome::CurrentRemovedLoadNext(next)
                }
            }
            _ => {
                self.rebuild_shuffle_order(self.current_index);
                RemoveOutcome::UnchangedCurrent
            }
        }
    }

    /// Moves an item from `from` to `to`, keeping `current_index` pointing at the same track.
    /// Returns `true` when the queue order changed.
    pub(crate) fn move_item(&mut self, from: usize, to: usize) -> bool {
        if from >= self.items.len() || to >= self.items.len() || from == to {
            return false;
        }
        let item = self.items.remove(from);
        self.items.insert(to, item);
        if let Some(cur) = self.current_index {
            self.current_index = Some(if cur == from {
                to
            } else if from < cur && to >= cur {
                cur - 1
            } else if from > cur && to <= cur {
                cur + 1
            } else {
                cur
            });
        }
        self.rebuild_shuffle_order(self.current_index);
        true
    }

    pub(crate) fn clear(&mut self) {
        self.items.clear();
        self.shuffle_order.clear();
        self.current_index = None;
    }

    pub(crate) fn set_repeat_mode(&mut self, mode: RepeatMode) {
        self.repeat_mode = mode;
    }

    pub(crate) fn toggle_shuffle(&mut self) {
        self.shuffle = !self.shuffle;
        if self.shuffle {
            self.rebuild_shuffle_order(self.current_index);
        } else {
            self.shuffle_order.clear();
        }
    }

    pub(crate) fn rebuild_shuffle_order(&mut self, anchor: Option<usize>) {
        if !self.shuffle {
            self.shuffle_order.clear();
            return;
        }
        let len = self.items.len();
        let mut rest: Vec<usize> = (0..len).filter(|&i| Some(i) != anchor).collect();
        // Fisher-Yates shuffle using UUIDv4 OS entropy.
        for i in (1..rest.len()).rev() {
            let bytes = *Uuid::new_v4().as_bytes();
            let rnd = u64::from_le_bytes(bytes[..8].try_into().unwrap()) as usize;
            rest.swap(i, rnd % (i + 1));
        }
        self.shuffle_order.clear();
        if let Some(a) = anchor
            && a < len
        {
            self.shuffle_order.push(a);
        }
        self.shuffle_order.extend(rest);
    }

    pub(crate) fn next_index(&self) -> Option<usize> {
        let cur = self.current_index?;
        if self.items.is_empty() {
            return None;
        }
        if self.shuffle && self.shuffle_order.len() == self.items.len() {
            let pos = self.shuffle_order.iter().position(|&i| i == cur)?;
            if pos + 1 < self.shuffle_order.len() {
                return Some(self.shuffle_order[pos + 1]);
            }
            return if self.repeat_mode == RepeatMode::All {
                self.shuffle_order.first().copied()
            } else {
                None
            };
        }
        if cur + 1 < self.items.len() {
            Some(cur + 1)
        } else if self.repeat_mode == RepeatMode::All {
            Some(0)
        } else {
            None
        }
    }

    pub(crate) fn prev_index(&self) -> Option<usize> {
        let cur = self.current_index?;
        if self.items.is_empty() {
            return None;
        }
        if self.shuffle && self.shuffle_order.len() == self.items.len() {
            let pos = self.shuffle_order.iter().position(|&i| i == cur)?;
            if pos > 0 {
                return Some(self.shuffle_order[pos - 1]);
            }
            return if self.repeat_mode == RepeatMode::All {
                self.shuffle_order.last().copied()
            } else {
                None
            };
        }
        if cur > 0 {
            Some(cur - 1)
        } else if self.repeat_mode == RepeatMode::All {
            Some(self.items.len() - 1)
        } else {
            None
        }
    }

    pub(crate) fn to_snapshot(&self, pre_resolved_next: bool) -> QueueSnapshot {
        QueueSnapshot {
            entries: self.items.iter().map(QueueEntry::from).collect(),
            current_index: self.current_index,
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
        assert_eq!(q.replace(items, 0), Some(0));
        q.set_current_index(Some(0));
        q.toggle_shuffle();

        let mut visited = vec![0];
        while let Some(next) = q.next_index() {
            visited.push(next);
            q.set_current_index(Some(next));
        }
        visited.sort_unstable();
        visited.dedup();
        assert_eq!(visited, vec![0, 1, 2, 3, 4, 5]);
    }
}
