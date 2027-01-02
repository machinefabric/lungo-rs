//! The memory of small objects.
//!
//! Compiled Lean code makes and frees small objects all the time, mostly of a few sizes, and often
//! a new one right after one of its size died. So each thread keeps, per size, a list of the blocks
//! it freed, and hands out the one freed last: it is still in the processor's cache, and neither
//! step needs a lock.
//!
//! Behind the threads stands one [`Store`]. It cuts memory of the system ([`os`]) into *chunks*,
//! these into *spans*, and each span into blocks of one size. A thread that runs out of a size
//! takes blocks from the store, and one that has freed much more than it uses gives blocks back.
//! A block may come back through any thread: it belongs to its span, never to the thread that first
//! had it. When all blocks of a span are back, the span can serve another size, and memory no
//! longer needed goes back to the system. Therefore
//!
//! * a thread that waits holds no more than its share ([`Store::share`]) for long, and one that
//!   ends holds nothing (the main thread of a program leaves its blocks to the next one that
//!   starts, since most often the process ends with it);
//! * after a peak the process becomes smaller again;
//! * where memory cannot be given back (WebAssembly), it is at least used again for any size.
//!
//! Objects above [`SMALL_MAX`] bytes come from the program's allocator, as does everything in a
//! build with `--cfg lungo_system_allocator`, for tools that watch each allocation. (Not a Cargo
//! feature: those add up over a whole build, and `--all-features` would turn it on.)

use crate::object::lean_internal_panic_out_of_memory;
use std::cell::{Cell, UnsafeCell};
use std::ptr::{self, null_mut};
use std::sync::{Mutex, MutexGuard, Once};

/// The largest object, in bytes, this memory is for.
pub const SMALL_MAX: usize = if cfg!(lungo_system_allocator) { 0 } else { 512 };
/// Sizes are multiples of this.
const STEP: usize = 8;
const CLASSES: usize = SMALL_MAX / STEP + 1;

/// A span's size and alignment, so that a block's address leads to its span.
const SPAN: usize = 64 * 1024;
/// A chunk's size and alignment. WebAssembly's memory grows by pages of one span.
const CHUNK: usize = if cfg!(target_family = "wasm") { SPAN } else { 4 * 1024 * 1024 };
const SPANS: usize = CHUNK / SPAN;
const ALL_SPANS: u64 = u64::MAX >> (64 - SPANS);

/// The first blocks of a size a thread gets; each further time it gets twice as much, up to a span.
const FIRST_RUN: usize = 1024;
/// A thread looks at what it holds after freeing at least this many bytes, and at most
/// [`MAX_BUDGET`].
const MIN_BUDGET: usize = 32 * 1024;
const MAX_BUDGET: usize = 512 * 1024;
/// What all threads together may hold unused, whatever the program's size.
const MIN_HELD: usize = 8 * 1024 * 1024;
/// What one thread may hold unused at most, so that the bytes of `Heap::allocated` stay in its
/// lower half.
const MAX_HELD: usize = 1024 * 1024 * 1024;

/// A free block: its first word leads to the next one of its list.
struct Block {
    next: *mut Block,
}

// ---------------------------------------------------------------------------------------------
// A thread's blocks
// ---------------------------------------------------------------------------------------------

/// What a thread holds of one size.
struct Class {
    /// Blocks it freed, last in, first out.
    free: *mut Block,
    /// Memory never used yet: blocks are cut from its front.
    fresh: *mut u8,
    fresh_end: *mut u8,
    /// How many bytes to take from the store next time.
    run: usize,
}

impl Class {
    /// A block of `size` bytes, the size of this class, if there is one.
    unsafe fn pop(&mut self, size: usize) -> Option<*mut u8> {
        unsafe {
            let block = self.free;
            if !block.is_null() {
                self.free = (*block).next;
                Some(block as *mut u8)
            } else if self.fresh != self.fresh_end {
                let block = self.fresh;
                self.fresh = block.add(size);
                Some(block)
            } else {
                None
            }
        }
    }
}

/// The blocks of a thread that has none.
const NOTHING: [Class; CLASSES] =
    [const { Class { free: null_mut(), fresh: null_mut(), fresh_end: null_mut(), run: FIRST_RUN } }; CLASSES];

struct Heap {
    classes: [Class; CLASSES],
    /// Whether the thread, when it ends, leaves its blocks to the next one as they are.
    leaves: bool,
    /// Since the last look: the objects allocated in the upper half, their bytes in the lower.
    allocated: u64,
    /// How many more bytes may be freed before the thread looks at what it holds.
    budget: isize,
    /// The bytes that lie unused in `classes`, as of the last look.
    held: isize,
    /// `budget` as it was set at the last look.
    budget_set: isize,
    /// The heartbeats counted before the last look.
    heartbeats: u64,
    /// The bytes this thread allocated and freed before the last look.
    total: (u64, u64),
    state: State,
}

#[derive(Clone, Copy, PartialEq)]
enum State {
    /// Has never asked the store.
    New,
    Open,
    /// The thread is ending and keeps nothing: what it still frees goes straight to the store.
    Closed,
}

const HEARTBEAT: u64 = 1 << 32;

thread_local! {
    // Without a destructor of its own, so that it can be used until the thread is gone, by the
    // destructors of other thread-local values too; `CLOSER` gives its blocks back.
    static HEAP: UnsafeCell<Heap> = const {
        UnsafeCell::new(Heap {
            classes: NOTHING,
            leaves: false,
            allocated: 0,
            budget: 0,
            held: 0,
            budget_set: 0,
            heartbeats: 0,
            total: (0, 0),
            state: State::New,
        })
    };
    static CLOSER: Closer = const { Closer(Cell::new(false)) };
}

/// This thread's heap. Only its address is taken through the thread-local's closure: with the work of an
/// allocation in there, the compiler leaves that work a function of its own in large callers.
#[inline(always)]
fn heap() -> *mut Heap {
    HEAP.with(UnsafeCell::get)
}

/// Closes the thread's heap when the thread ends.
struct Closer(Cell<bool>);

impl Drop for Closer {
    fn drop(&mut self) {
        if self.0.get() {
            unsafe { (*heap()).close() };
        }
    }
}

/// Says that the calling thread runs a program's `main`. When it ends, mostly the process does too, and to
/// give its blocks back one by one would be for nothing: the next thread that starts gets them as they are.
pub fn leave_blocks_to_the_next_thread() {
    unsafe { (*heap()).leaves = true };
}

/// Rounds the size of an object up to a multiple of [`STEP`].
#[inline(always)]
pub const fn round(size: usize) -> usize {
    (size + STEP - 1) & !(STEP - 1)
}

/// Memory for an object of `size` bytes, counting `beats` (0 or 1) heartbeats.
///
/// # Safety
///
/// `size` is a multiple of [`STEP`] between [`STEP`] and [`SMALL_MAX`].
#[inline(always)]
pub unsafe fn alloc(size: usize, beats: u64) -> *mut u8 {
    let h = heap();
    unsafe {
        (*h).allocated = (*h).allocated.wrapping_add(beats * HEARTBEAT + size as u64);
        let class = (&raw mut (*h).classes as *mut Class).add(size / STEP);
        let block = (*class).free;
        if block.is_null() {
            return alloc_fresh(h, class, size);
        }
        (*class).free = (*block).next;
        block as *mut u8
    }
}

#[inline]
unsafe fn alloc_fresh(h: *mut Heap, class: *mut Class, size: usize) -> *mut u8 {
    unsafe {
        let block = (*class).fresh;
        if block == (*class).fresh_end {
            return (*h).refill(size);
        }
        (*class).fresh = block.add(size);
        block
    }
}

/// Takes back the memory of an object.
///
/// # Safety
///
/// `block` came from [`alloc`] with the same `size`, on any thread, and is used no more.
#[inline(always)]
pub unsafe fn free(block: *mut u8, size: usize) {
    unsafe {
        free_uncounted(block, size);
        count_freed(size);
    }
}

/// [`free`] for one of many blocks. The caller adds their sizes up and passes the sum to
/// [`count_freed`], at the latest when it exceeds [`COUNT_BY`].
///
/// # Safety
///
/// As for [`free`].
#[inline(always)]
pub unsafe fn free_uncounted(block: *mut u8, size: usize) {
    unsafe {
        let class = (&raw mut (*heap()).classes as *mut Class).add(size / STEP);
        let block = block as *mut Block;
        (*block).next = (*class).free;
        (*class).free = block;
    }
}

pub const COUNT_BY: usize = 32 * 1024;

/// Counts freed bytes, and now and then looks at what the thread holds.
#[inline(always)]
pub fn count_freed(bytes: usize) {
    let h = heap();
    unsafe {
        (*h).budget -= bytes as isize;
        if (*h).budget < 0 {
            (*h).look();
        }
    }
}

/// Counts heartbeats apart from an allocation.
#[inline]
pub fn add_heartbeat() {
    let h = heap();
    unsafe { (*h).heartbeats = (*h).heartbeats.wrapping_add(1) };
}

/// The heartbeats of this thread: one for each small object it allocated.
pub fn heartbeats() -> u64 {
    let h = heap();
    unsafe { (*h).heartbeats.wrapping_add((*h).allocated >> 32) }
}

pub fn set_heartbeats(n: u64) {
    let h = heap();
    unsafe { (*h).heartbeats = n.wrapping_sub((*h).allocated >> 32) };
}

/// The bytes this thread has allocated and freed in all.
#[doc(hidden)]
pub fn total() -> (u64, u64) {
    let h = heap();
    unsafe {
        let (allocated, freed) = (*h).since_last_look();
        ((*h).total.0 + allocated, (*h).total.1 + freed)
    }
}

impl Heap {
    /// The bytes allocated and freed since the last look.
    fn since_last_look(&self) -> (u64, u64) {
        (self.allocated & (HEARTBEAT - 1), (self.budget_set - self.budget) as u64)
    }

    /// Brings `held` and `heartbeats` up to date with what was allocated and freed since.
    fn settle(&mut self) {
        let (allocated, freed) = self.since_last_look();
        self.held += freed as isize - allocated as isize;
        self.total = (self.total.0 + allocated, self.total.1 + freed);
        self.heartbeats = self.heartbeats.wrapping_add(self.allocated >> 32);
        self.allocated = 0;
        self.budget_set = self.budget;
    }

    fn set_budget(&mut self, budget: usize) {
        self.budget = budget as isize;
        self.budget_set = self.budget;
    }

    /// Makes sure that what the thread holds is given back when it ends.
    fn open(&mut self) {
        at_fork::watch();
        if CLOSER.try_with(|c| c.0.set(true)).is_ok() {
            self.state = State::Open;
            store().threads += 1;
        } else {
            // The thread is ending already, and has used no Lean value before.
            self.state = State::Closed;
        }
    }

    /// A block of `size` bytes, when the thread has none left.
    #[cold]
    #[inline(never)]
    unsafe fn refill(&mut self, size: usize) -> *mut u8 {
        if self.state == State::New {
            self.open();
            if self.state == State::Open && self.adopt() {
                let class = &mut self.classes[size / STEP];
                if let Some(block) = unsafe { class.pop(size) } {
                    return block;
                }
            }
        }
        self.settle();
        let class = &mut self.classes[size / STEP];
        let want = if self.state == State::Closed { size } else { class.run.max(size) };
        class.run = (class.run * 2).min(SPAN);
        let got = unsafe { store().take(size, want) };
        // With the lock released: ending the process frees values too.
        let bytes = match got.unwrap_or_else(|| lean_internal_panic_out_of_memory()) {
            Taken::Blocks { first, bytes } => {
                class.free = first;
                bytes
            }
            Taken::Fresh { from, bytes } => {
                class.fresh = from;
                class.fresh_end = unsafe { from.add(bytes) };
                bytes
            }
        };
        self.held += bytes as isize;
        // The block asked for is counted already, by the allocation that came here.
        unsafe { class.pop(size) }.expect("the store gives at least one block")
    }

    /// Takes over what the main thread of a program left, if this thread has nothing of its own.
    fn adopt(&mut self) -> bool {
        if self.classes.iter().any(|c| !c.free.is_null() || c.fresh != c.fresh_end) {
            return false;
        }
        let Some((classes, held)) = store().left.take() else { return false };
        self.classes = *classes;
        self.held += held;
        true
    }

    /// Gives blocks back to the store if the thread holds more than its share.
    #[cold]
    #[inline(never)]
    unsafe fn look(&mut self) {
        if self.state == State::New {
            self.open();
        }
        self.settle();
        if self.state == State::Closed {
            unsafe { self.give_back(usize::MAX) };
            self.set_budget(0);
            return;
        }
        let share = store().share();
        if self.held > share as isize {
            // No more than what is too much: a little at a time, while it is still in the cache.
            unsafe { self.give_back(self.held as usize - share) };
        }
        self.set_budget((share / 4).clamp(MIN_BUDGET, MAX_BUDGET));
    }

    /// Gives back freed blocks, about `bytes` of them. It takes the ones freed last, which the
    /// processor still has in its cache: a thread that holds too much is freeing, not allocating.
    unsafe fn give_back(&mut self, bytes: usize) {
        let mut left = bytes;
        while left > 0 {
            let used = self.classes.iter().filter(|c| !c.free.is_null()).count();
            if used == 0 {
                return;
            }
            // From every size alike, until the small lists are empty and the large one is left.
            let each = left.div_ceil(used);
            for (i, class) in self.classes.iter_mut().enumerate() {
                let size = i * STEP;
                let mut given = 0;
                while given < each && !class.free.is_null() {
                    // In portions, so that no other thread waits for long.
                    let mut store = store();
                    for _ in 0..1024 {
                        let block = class.free;
                        if block.is_null() || given >= each {
                            break;
                        }
                        unsafe {
                            class.free = (*block).next;
                            store.put(block, size);
                        }
                        given += size;
                    }
                }
                self.held -= given as isize;
                left = left.saturating_sub(given);
            }
        }
    }

    /// Gives back everything; the thread is ending.
    unsafe fn close(&mut self) {
        self.settle();
        if self.leaves {
            let classes = std::mem::replace(&mut self.classes, NOTHING);
            let mut store = store();
            if store.left.is_none() {
                store.left = Some((Box::new(classes), self.held));
                store.threads -= 1;
                drop(store);
                return self.closed();
            }
            self.classes = classes;
        }
        unsafe { self.give_back(usize::MAX) };
        let mut store = store();
        for (i, class) in self.classes.iter_mut().enumerate() {
            if class.fresh != class.fresh_end {
                unsafe { store.put_fresh(class.fresh, class.fresh_end, i * STEP) };
            }
            class.fresh = null_mut();
            class.fresh_end = null_mut();
        }
        store.threads -= 1;
        drop(store);
        self.closed();
    }

    fn closed(&mut self) {
        self.held = 0;
        self.state = State::Closed;
        self.set_budget(0);
    }
}

// ---------------------------------------------------------------------------------------------
// The store
// ---------------------------------------------------------------------------------------------

/// The start of every span.
#[repr(C)]
struct Span {
    /// Its blocks that no thread has.
    free: *mut Block,
    /// Their bytes.
    free_bytes: usize,
    /// The bytes cut into blocks so far, from the front. The span is unused when all are free.
    cut: usize,
    /// The size of its blocks.
    size: usize,
    /// Its neighbours among the spans of its size that have free blocks.
    next: *mut Span,
    prev: *mut Span,
    listed: bool,
}

/// Follows the [`Span`] at the start of a chunk's first span.
#[repr(C)]
struct Chunk {
    /// The spans not in use, one bit each.
    unused: u64,
    /// Those of them that take no memory of the system.
    bare: u64,
    /// Its neighbours among the chunks with unused spans.
    next: *mut Chunk,
    prev: *mut Chunk,
}

const SPAN_HEADER: usize = size_of::<Span>().next_multiple_of(64);
const CHUNK_HEADER: usize = size_of::<Chunk>().next_multiple_of(64);

enum Taken {
    /// A list of free blocks.
    Blocks { first: *mut Block, bytes: usize },
    /// Memory to cut blocks from.
    Fresh { from: *mut u8, bytes: usize },
}

struct Store {
    /// For each size, the spans with free blocks.
    partial: [*mut Span; CLASSES],
    /// For each size, the span that fresh blocks are cut from.
    cutting: [*mut Span; CLASSES],
    /// The chunks with unused spans.
    chunks: *mut Chunk,
    /// How many chunks there are.
    mapped: usize,
    /// The unused spans that still take memory of the system, and those that do not.
    idle: usize,
    bare: usize,
    /// The threads that hold blocks.
    threads: usize,
    /// What the main thread of a program held when it ended, and how much of it lay unused.
    left: Option<(Box<[Class; CLASSES]>, isize)>,
}

// SAFETY: the store owns what its pointers lead to, and is reached through its lock alone.
unsafe impl Send for Store {}

static STORE: Mutex<Store> = Mutex::new(Store {
    partial: [null_mut(); CLASSES],
    cutting: [null_mut(); CLASSES],
    chunks: null_mut(),
    mapped: 0,
    idle: 0,
    bare: 0,
    threads: 0,
    left: None,
});

fn store() -> MutexGuard<'static, Store> {
    // Nothing panics while it is held but for lack of memory, which ends the process.
    STORE.lock().unwrap_or_else(|e| e.into_inner())
}

fn span_of(block: *mut Block) -> *mut Span {
    block.map_addr(|a| a & !(SPAN - 1)) as *mut Span
}

fn chunk_of(span: *mut Span) -> *mut Chunk {
    unsafe { span.map_addr(|a| a & !(CHUNK - 1)).byte_add(SPAN_HEADER) as *mut Chunk }
}

fn index_in_chunk(span: *mut Span) -> usize {
    (span.addr() & (CHUNK - 1)) / SPAN
}

/// Where the blocks of `span` begin.
fn blocks_offset(span: *mut Span) -> usize {
    SPAN_HEADER + if index_in_chunk(span) == 0 { CHUNK_HEADER } else { 0 }
}

impl Store {
    /// How much memory the store has of the system, in spans.
    fn taken(&self) -> usize {
        self.mapped * SPANS - self.bare
    }

    /// How many bytes one thread may hold unused: together a sixteenth of the memory in use.
    fn share(&self) -> usize {
        ((self.taken() * SPAN / 16).max(MIN_HELD) / self.threads.max(1)).clamp(MIN_BUDGET, MAX_HELD)
    }

    /// Blocks of `size`, `want` bytes of them or somewhat less, at least one. `None` when the
    /// system has no memory left.
    unsafe fn take(&mut self, size: usize, want: usize) -> Option<Taken> {
        let class = size / STEP;
        unsafe {
            let span = self.partial[class];
            if !span.is_null() {
                let first = (*span).free;
                if (*span).free_bytes <= want {
                    let bytes = ptr::replace(&raw mut (*span).free_bytes, 0);
                    (*span).free = null_mut();
                    self.unlist(span);
                    return Some(Taken::Blocks { first, bytes });
                }
                let mut last = first;
                let mut bytes = size;
                while bytes + size <= want {
                    last = (*last).next;
                    bytes += size;
                }
                (*span).free = ptr::replace(&raw mut (*last).next, null_mut());
                (*span).free_bytes -= bytes;
                return Some(Taken::Blocks { first, bytes });
            }
            let mut span = self.cutting[class];
            if span.is_null() {
                span = self.take_span()?;
                span.write(Span {
                    free: null_mut(),
                    free_bytes: 0,
                    cut: 0,
                    size,
                    next: null_mut(),
                    prev: null_mut(),
                    listed: false,
                });
                self.cutting[class] = span;
            }
            let start = blocks_offset(span);
            let left = (SPAN - start - (*span).cut) / size;
            let bytes = (want / size).clamp(1, left) * size;
            let from = (span as *mut u8).add(start + (*span).cut);
            (*span).cut += bytes;
            if left * size == bytes {
                self.cutting[class] = null_mut();
            }
            Some(Taken::Fresh { from, bytes })
        }
    }

    /// Takes a free block back into its span.
    #[inline(always)]
    unsafe fn put(&mut self, block: *mut Block, size: usize) {
        unsafe {
            let span = span_of(block);
            debug_assert_eq!((*span).size, size);
            (*block).next = (*span).free;
            (*span).free = block;
            (*span).free_bytes += size;
            if !(*span).listed || (*span).free_bytes == (*span).cut {
                self.settle(span);
            }
        }
    }

    /// Takes back memory cut for blocks but never used for one.
    unsafe fn put_fresh(&mut self, from: *mut u8, end: *mut u8, size: usize) {
        unsafe {
            let span = span_of(from as *mut Block);
            let cut_end = (span as *mut u8).add(blocks_offset(span) + (*span).cut);
            let class = size / STEP;
            if end == cut_end && (self.cutting[class].is_null() || self.cutting[class] == span) {
                (*span).cut -= end.addr() - from.addr();
                self.cutting[class] = span;
                self.settle(span);
                return;
            }
            let mut block = from;
            while block != end {
                self.put(block as *mut Block, size);
                block = block.add(size);
            }
        }
    }

    /// Lists `span` if it has free blocks, or gives it up if no block of it is in use.
    unsafe fn settle(&mut self, span: *mut Span) {
        unsafe {
            if (*span).free_bytes == (*span).cut {
                if (*span).listed {
                    self.unlist(span);
                }
                let class = (*span).size / STEP;
                if self.cutting[class] == span {
                    self.cutting[class] = null_mut();
                }
                self.give_up(span);
            } else if !(*span).listed && (*span).free_bytes > 0 {
                let head = &mut self.partial[(*span).size / STEP];
                (*span).next = *head;
                (*span).prev = null_mut();
                (*span).listed = true;
                if !(*head).is_null() {
                    (**head).prev = span;
                }
                *head = span;
            }
        }
    }

    unsafe fn unlist(&mut self, span: *mut Span) {
        unsafe {
            let (next, prev) = ((*span).next, (*span).prev);
            if prev.is_null() {
                self.partial[(*span).size / STEP] = next;
            } else {
                (*prev).next = next;
            }
            if !next.is_null() {
                (*next).prev = prev;
            }
            (*span).listed = false;
        }
    }

    /// An unused span, one that has memory of the system if there is one in the first chunk.
    unsafe fn take_span(&mut self) -> Option<*mut Span> {
        unsafe {
            if self.chunks.is_null() {
                let base = os::map(CHUNK, self.mapped >= 2);
                if base.is_null() {
                    return None;
                }
                let chunk = base.add(SPAN_HEADER) as *mut Chunk;
                chunk.write(Chunk { unused: ALL_SPANS, bare: ALL_SPANS, next: null_mut(), prev: null_mut() });
                self.chunks = chunk;
                self.mapped += 1;
                self.bare += SPANS;
            }
            let chunk = self.chunks;
            let warm = (*chunk).unused & !(*chunk).bare;
            let i = (if warm != 0 { warm } else { (*chunk).unused }).trailing_zeros() as usize;
            let bit = 1u64 << i;
            let span = (chunk as *mut u8).sub(SPAN_HEADER).add(i * SPAN);
            if (*chunk).bare & bit == 0 {
                self.idle -= 1;
            } else {
                if !os::restore(span, SPAN) {
                    return None;
                }
                (*chunk).bare &= !bit;
                self.bare -= 1;
            }
            (*chunk).unused &= !bit;
            if (*chunk).unused == 0 {
                self.unlist_chunk(chunk);
            }
            Some(span as *mut Span)
        }
    }

    /// Keeps a span for later. When too many are kept, gives memory back to the system.
    unsafe fn give_up(&mut self, span: *mut Span) {
        unsafe {
            let chunk = chunk_of(span);
            if (*chunk).unused == 0 {
                (*chunk).next = self.chunks;
                (*chunk).prev = null_mut();
                if !self.chunks.is_null() {
                    (*self.chunks).prev = chunk;
                }
                self.chunks = chunk;
            }
            (*chunk).unused |= 1 << index_in_chunk(span);
            self.idle += 1;
            let most = self.most_idle();
            if os::GIVES_BACK && self.idle > most {
                // By half, so that it is not done again soon: whole chunks first, then large parts
                // of chunks, and single spans only if need be.
                for least in [SPANS, SPANS / 4, 1] {
                    self.trim(most / 2, least);
                }
            }
        }
    }

    /// How many unused spans may be kept: a quarter of the memory in use, or a little.
    fn most_idle(&self) -> usize {
        (self.taken() / 4).max(MIN_HELD / SPAN)
    }

    /// Gives back the memory of chunks with at least `least` unused spans until `keep` are left.
    unsafe fn trim(&mut self, keep: usize, least: usize) {
        unsafe {
            let mut next = self.chunks;
            while self.idle > keep && !next.is_null() {
                let chunk = next;
                next = (*chunk).next;
                let warm = (*chunk).unused & !(*chunk).bare;
                let base = (chunk as *mut u8).sub(SPAN_HEADER);
                if (*chunk).unused == ALL_SPANS {
                    self.idle -= warm.count_ones() as usize;
                    self.bare -= SPANS - warm.count_ones() as usize;
                    self.mapped -= 1;
                    self.unlist_chunk(chunk);
                    os::unmap(base, CHUNK);
                } else if warm.count_ones() as usize >= least {
                    // The first span stays, since the chunk's own header is in it.
                    let mut rest = warm & !1;
                    while rest != 0 {
                        let from = rest.trailing_zeros() as usize;
                        let n = (!(rest >> from)).trailing_zeros() as usize;
                        let run = (u64::MAX >> (64 - n)) << from;
                        if os::discard(base.add(from * SPAN), n * SPAN) {
                            (*chunk).bare |= run;
                            self.idle -= n;
                            self.bare += n;
                        }
                        rest &= !run;
                    }
                }
            }
        }
    }

    unsafe fn unlist_chunk(&mut self, chunk: *mut Chunk) {
        unsafe {
            let (next, prev) = ((*chunk).next, (*chunk).prev);
            if prev.is_null() {
                self.chunks = next;
            } else {
                (*prev).next = next;
            }
            if !next.is_null() {
                (*next).prev = prev;
            }
        }
    }
}

/// How much memory the store has of the system, and how much of it is unused but kept.
#[doc(hidden)]
pub fn usage() -> (usize, usize) {
    let s = store();
    (s.taken() * SPAN, s.idle * SPAN)
}

// ---------------------------------------------------------------------------------------------
// The system
// ---------------------------------------------------------------------------------------------

/// A process that forks has one thread in the child. If another one held the store's lock at that
/// moment, nobody would ever release it there, so the forking thread takes it for the time.
mod at_fork {
    use super::*;

    static WATCH: Once = Once::new();

    #[cfg(unix)]
    pub fn watch() {
        struct Held(UnsafeCell<Option<MutexGuard<'static, Store>>>);
        // SAFETY: written and read by the thread that forks alone, while it holds the lock.
        unsafe impl Sync for Held {}
        static HELD: Held = Held(UnsafeCell::new(None));
        extern "C" fn before() {
            let guard = store();
            unsafe { *HELD.0.get() = Some(guard) };
        }
        extern "C" fn parent() {
            drop(unsafe { (*HELD.0.get()).take() });
        }
        extern "C" fn child() {
            if let Some(mut store) = unsafe { (*HELD.0.get()).take() } {
                store.threads = store.threads.min(1);
            }
        }
        WATCH.call_once(|| unsafe {
            libc::pthread_atfork(Some(before), Some(parent), Some(child));
        });
    }

    #[cfg(not(unix))]
    pub fn watch() {
        WATCH.call_once(|| {});
    }
}

#[cfg(unix)]
mod os {
    use std::ptr::null_mut;

    pub const GIVES_BACK: bool = true;

    /// Null when the system has no memory left.
    unsafe fn reserve(at: *mut u8, len: usize, flags: libc::c_int) -> *mut u8 {
        unsafe {
            let p = libc::mmap(
                at.cast(),
                len,
                libc::PROT_READ | libc::PROT_WRITE,
                libc::MAP_PRIVATE | libc::MAP_ANON | flags,
                -1,
                0,
            );
            if p == libc::MAP_FAILED { null_mut() } else { p.cast() }
        }
    }

    /// New memory of `len` bytes at a multiple of `len`, or null; `large` when the program already
    /// has much.
    pub unsafe fn map(len: usize, large: bool) -> *mut u8 {
        unsafe {
            let p = reserve(null_mut(), 2 * len, 0);
            if p.is_null() {
                return p;
            }
            let base = p.add(p.align_offset(len));
            let before = base.offset_from_unsigned(p);
            if before > 0 {
                libc::munmap(p.cast(), before);
            }
            libc::munmap(base.add(len).cast(), len - before);
            // Pages of 2 MB save a program that fills much memory most of its page faults. A small
            // one would only become larger by them.
            #[cfg(any(target_os = "linux", target_os = "android"))]
            if large {
                libc::madvise(base.cast(), len, libc::MADV_HUGEPAGE);
            }
            let _ = large;
            base
        }
    }

    pub unsafe fn unmap(p: *mut u8, len: usize) {
        unsafe { libc::munmap(p.cast(), len) };
    }

    /// Gives the memory of a part of a chunk back; the addresses stay. Whether it worked.
    pub unsafe fn discard(p: *mut u8, len: usize) -> bool {
        #[cfg(any(target_os = "linux", target_os = "android"))]
        unsafe {
            libc::madvise(p.cast(), len, libc::MADV_DONTNEED) == 0
        }
        // Elsewhere that advice may be put off or ignored. New pages in place of the old ones
        // release them at once.
        #[cfg(not(any(target_os = "linux", target_os = "android")))]
        unsafe {
            !reserve(p, len, libc::MAP_FIXED).is_null()
        }
    }

    /// Makes a part given back usable again. Whether it worked.
    pub unsafe fn restore(_: *mut u8, _: usize) -> bool {
        true
    }
}

#[cfg(windows)]
mod os {
    use std::ptr::null_mut;
    use windows_sys::Win32::System::Memory::{
        MEM_COMMIT, MEM_DECOMMIT, MEM_RELEASE, MEM_RESERVE, PAGE_READWRITE, VirtualAlloc, VirtualFree,
    };

    pub const GIVES_BACK: bool = true;

    /// New addresses of `len` bytes at a multiple of `len`, without memory, or null: `restore` gives
    /// a part its memory. The first span has it from the start, for the chunk's header.
    pub unsafe fn map(len: usize, _large: bool) -> *mut u8 {
        unsafe {
            // Windows cannot give back a part of what was reserved, so the place is found first
            // and then reserved alone. Another thread may take it in between.
            for _ in 0..64 {
                let p = VirtualAlloc(null_mut(), 2 * len, MEM_RESERVE, PAGE_READWRITE) as *mut u8;
                if p.is_null() {
                    break;
                }
                let base = p.add(p.align_offset(len));
                VirtualFree(p.cast(), 0, MEM_RELEASE);
                let base = VirtualAlloc(base.cast(), len, MEM_RESERVE, PAGE_READWRITE) as *mut u8;
                if !base.is_null() {
                    if restore(base, super::SPAN) {
                        return base;
                    }
                    unmap(base, len);
                    break;
                }
            }
            null_mut()
        }
    }

    pub unsafe fn unmap(p: *mut u8, _len: usize) {
        unsafe { VirtualFree(p.cast(), 0, MEM_RELEASE) };
    }

    pub unsafe fn discard(p: *mut u8, len: usize) -> bool {
        unsafe { VirtualFree(p.cast(), len, MEM_DECOMMIT) != 0 }
    }

    pub unsafe fn restore(p: *mut u8, len: usize) -> bool {
        unsafe { !VirtualAlloc(p.cast(), len, MEM_COMMIT, PAGE_READWRITE).is_null() }
    }
}

#[cfg(target_family = "wasm")]
mod os {
    /// WebAssembly's memory only grows.
    pub const GIVES_BACK: bool = false;

    pub unsafe fn map(len: usize, _large: bool) -> *mut u8 {
        // A page is 64 KB, the size of a span and here of a chunk.
        let page = std::arch::wasm32::memory_grow(0, len / super::SPAN);
        if page == usize::MAX {
            return std::ptr::null_mut();
        }
        std::ptr::with_exposed_provenance_mut(page * super::SPAN)
    }

    pub unsafe fn unmap(_: *mut u8, _: usize) {}

    pub unsafe fn discard(_: *mut u8, _: usize) -> bool {
        false
    }

    pub unsafe fn restore(_: *mut u8, _: usize) -> bool {
        true
    }
}
