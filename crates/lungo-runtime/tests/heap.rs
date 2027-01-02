//! The memory of small objects: what programs of one and of many threads get, and what goes back.

use lungo_runtime::*;
use std::collections::HashMap;
use std::sync::mpsc::{Receiver, channel, sync_channel};
use std::sync::{Barrier, Mutex};

const MIB: usize = 1024 * 1024;

/// The tests look at the memory of the whole process, so they run one after the other, each on a
/// thread that is gone, with all it held, before the next one begins.
fn alone(test: impl FnOnce() + Send) {
    static ALONE: Mutex<()> = Mutex::new(());
    let _alone = ALONE.lock().unwrap_or_else(|e| e.into_inner());
    on_a_thread(test);
}

/// Waits for the thread to be gone, its destructors included, which a scope's end does not.
fn join<R>(thread: std::thread::ScopedJoinHandle<'_, R>) -> R {
    thread.join().expect("the thread did not panic")
}

/// On a thread of its own, which ends with what it holds.
fn on_a_thread<R: Send>(f: impl FnOnce() -> R + Send) -> R {
    std::thread::scope(|s| join(s.spawn(f)))
}

/// Bytes the runtime has of the system.
fn mapped() -> usize {
    heap::usage().0
}

/// What of it is in use, or held by threads.
fn in_use() -> usize {
    let (mapped, unused) = heap::usage();
    mapped - unused
}

/// Bytes of memory the process takes at this moment.
#[cfg(target_os = "linux")]
fn resident() -> usize {
    let text = std::fs::read_to_string("/proc/self/statm").expect("Linux tells it");
    text.split(' ').nth(1).expect("the second number").parse::<usize>().expect("a number") * 4096
}

unsafe fn cons(head: Obj, tail: Obj) -> Obj {
    unsafe {
        let o = lean_alloc_ctor(1, 2, 0);
        lean_ctor_set(o, 0, head);
        lean_ctor_set(o, 1, tail);
        o
    }
}

/// A list of `n` numbers, 24 bytes each.
unsafe fn list(n: usize) -> Obj {
    unsafe { (0..n).fold(lean_box(0), |l, i| cons(lean_box(i), l)) }
}

/// TEST0422: blocks of every size never overlap, whatever the order they are freed in
#[test]
fn test0422_blocks_never_overlap() {
    alone(|| {
        on_a_thread(|| unsafe {
            let mut seed = 7u64;
            let mut random = move |below: usize| {
                seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
                (seed >> 33) as usize % below
            };
            // Every object is filled with its own number, and must still hold it when it is freed.
            let mut live: Vec<(Obj, usize, u8)> = Vec::new();
            let mut fields: HashMap<usize, usize> = HashMap::new();
            for step in 0..400_000usize {
                if live.len() < 5000 && random(5) < 3 || live.is_empty() {
                    let size = 1 + random(600);
                    let o = lean_alloc_sarray(1, size, size);
                    let mark = step as u8;
                    lean_sarray_cptr(o).write_bytes(mark, size);
                    *fields.entry(size).or_default() += 1;
                    live.push((o, size, mark));
                } else {
                    let (o, size, mark) = live.swap_remove(random(live.len()));
                    let bytes = std::slice::from_raw_parts(lean_sarray_cptr(o), size);
                    assert!(bytes.iter().all(|b| *b == mark), "an array of {size} bytes was written over");
                    assert_eq!((lean_sarray_size(o), lean_ptr_tag(o)), (size, LEAN_SCALAR_ARRAY));
                    lean_dec(o);
                }
            }
            assert!(fields.len() > 590, "every size was used");
            live.into_iter().for_each(|(o, ..)| lean_dec(o));
        });
    });
}

/// TEST0423: an object tells its size, and the bytes that fill up its last word are zero
#[test]
fn test0423_an_object_tells_its_size_and_ends_in_zeros() {
    alone(|| {
        unsafe {
            for scalars in 1..=1000usize {
                // First a block full of ones, which is then used again.
                let used = lean_alloc_ctor(0, 1, scalars);
                std::ptr::write_bytes(lean_ctor_obj_cptr(used) as *mut u8, 0xff, size_of::<Obj>() + scalars);
                lean_ctor_set(used, 0, lean_box(0));
                lean_dec(used);
                let o = lean_alloc_ctor(3, 1, scalars);
                let exact = 8 + size_of::<Obj>() + scalars;
                let size = lean_object_byte_size(o);
                if exact <= heap::SMALL_MAX {
                    assert_eq!(size, exact.next_multiple_of(8));
                    let rest = std::slice::from_raw_parts((o.ptr() as *const u8).add(exact), size - exact);
                    assert!(rest.iter().all(|b| *b == 0), "{scalars} bytes of scalars");
                } else {
                    assert_eq!(size, exact);
                }
                assert_eq!((lean_ptr_tag(o), lean_ctor_num_objs(o), lean_is_exclusive(o)), (3, 1, true));
                lean_ctor_set(o, 0, lean_box(0));
                lean_dec(o);
            }
        }
    });
}

/// TEST0424: after a large peak the process becomes small again, though the thread lives on
#[test]
#[cfg(not(lungo_system_allocator))]
fn test0424_after_a_peak_the_process_becomes_small_again() {
    alone(|| {
        on_a_thread(|| unsafe {
            let (before, used_before) = (mapped(), in_use());
            #[cfg(target_os = "linux")]
            let resident_before = resident();
            for round in 0..3 {
                let l = list(10_000_000);
                assert!(in_use() >= used_before + 228 * MIB, "the list takes 229 MB");
                #[cfg(target_os = "linux")]
                assert!(resident() >= resident_before + 220 * MIB);
                lean_dec(l);
                // The thread may hold 8 MB and the store keep as much, whatever the peak was.
                assert!(mapped() <= before + 24 * MIB, "round {round}: {} MB stay", (mapped() - before) / MIB);
                #[cfg(target_os = "linux")]
                assert!(resident() <= resident_before + 24 * MIB, "round {round}: {} MB stay", resident() / MIB);
            }
        });
    });
}

/// TEST0425: memory goes back though some objects of every part of it stay in use
#[test]
#[cfg(all(target_os = "linux", not(lungo_system_allocator)))]
fn test0425_memory_goes_back_around_what_stays_in_use() {
    alone(|| {
        on_a_thread(|| unsafe {
            let before = resident();
            // One object in 50,000 stays: about three in each chunk of 4 MB.
            let (mut stay, mut go) = (Vec::new(), Vec::new());
            for i in 0..10_000_000usize {
                let o = cons(lean_box(i), lean_box(0));
                if i % 50_000 == 0 { stay.push(o) } else { go.push(o) }
            }
            go.into_iter().for_each(|o| lean_dec(o));
            assert!(resident() <= before + 60 * MIB, "{} MB stay", (resident() - before) / MIB);
            for (i, o) in stay.iter().enumerate() {
                assert_eq!(lean_unbox(lean_ctor_get(*o, 0)), i * 50_000);
                lean_dec(*o);
            }
        });
    });
}

/// TEST0426: what one thread makes and another frees is used again
#[test]
#[cfg(not(lungo_system_allocator))]
fn test0426_what_one_thread_makes_and_another_frees_is_used_again() {
    alone(|| {
        let before = in_use();
        let (send, receive) = sync_channel::<SendObj>(4);
        std::thread::scope(|s| {
            let makes = s.spawn(move || unsafe {
                for _ in 0..2000 {
                    let l = list(10_000);
                    lean_mark_mt(l);
                    send.send(SendObj(l)).expect("the other thread receives");
                }
            });
            let frees = s.spawn(move || unsafe {
                for l in receive {
                    lean_dec({ l }.0);
                    // 480 MB pass in all; the two threads may hold 8 MB, and five lists are on the way.
                    assert!(in_use() <= before + 24 * MIB, "{} MB in use", (in_use() - before) / MIB);
                }
            });
            join(makes);
            join(frees);
        });
        assert!(in_use() <= before + MIB, "both threads ended and hold nothing");
    });
}

/// TEST0427: threads that end, or wait, do not add up
#[test]
#[cfg(not(lungo_system_allocator))]
fn test0427_threads_that_end_or_wait_do_not_add_up() {
    alone(|| {
        // One after another: each uses many sizes and ends.
        let some_of_every_size = || unsafe {
            let all: Vec<Obj> = (1..=500).map(|n| lean_alloc_sarray(1, n, n)).collect();
            all.into_iter().for_each(|o| lean_dec(o));
        };
        on_a_thread(some_of_every_size);
        let before = in_use();
        for _ in 0..1000 {
            on_a_thread(some_of_every_size);
        }
        assert!(in_use() <= before, "ended threads hold {} bytes", in_use() - before);

        // All at once, and then they wait: threads that used a little of every size, and threads that
        // had 2 MB in use. Spans are shared, so they do not hold one of each size each.
        for (used, most) in [(0, 250), (90_000, 500)] {
            let threads = 300;
            let (waiting, done) = (Barrier::new(threads + 1), Barrier::new(threads + 1));
            std::thread::scope(|s| {
                let all: Vec<_> = (0..threads)
                    .map(|_| {
                        s.spawn(|| unsafe {
                            some_of_every_size();
                            lean_dec(list(used));
                            waiting.wait();
                            done.wait();
                        })
                    })
                    .collect();
                waiting.wait();
                let each = (in_use() - before) / threads;
                done.wait();
                all.into_iter().for_each(join);
                assert!(each <= most * 1024, "a waiting thread holds {} KB", each / 1024);
            });
        }
        assert!(in_use() <= before, "all ended");
    });
}

/// TEST0428: values are freed and made while a thread ends, after its memory was given back
#[test]
#[cfg(not(lungo_system_allocator))]
fn test0428_values_are_freed_and_made_while_a_thread_ends() {
    alone(|| {
        struct Late(std::cell::Cell<Option<Obj>>);
        impl Drop for Late {
            fn drop(&mut self) {
                unsafe {
                    lean_dec(self.0.take().expect("set below"));
                    let l = list(1000);
                    assert_eq!(lean_unbox(lean_ctor_get(l, 0)), 999);
                    lean_dec(l);
                }
            }
        }
        thread_local! { static LATE: Late = const { Late(std::cell::Cell::new(None)) }; }
        let run = || unsafe {
            // Used before the thread's first object, so that it is dropped after the thread's memory.
            LATE.with(|_| ());
            let l = list(50_000);
            LATE.with(|late| late.0.set(Some(l)));
        };
        on_a_thread(run);
        let before = in_use();
        for _ in 0..50 {
            on_a_thread(run);
        }
        assert!(in_use() <= before, "{} bytes are lost", in_use() - before);
    });
}

/// TEST0429: a thread that only frees gives back what it was handed
#[test]
#[cfg(not(lungo_system_allocator))]
fn test0429_a_thread_that_only_frees_gives_back() {
    alone(|| {
        let before = in_use();
        let (send, receive) = channel::<SendObj>();
        std::thread::scope(|s| {
            // This thread has never made an object.
            let frees = s.spawn(move || {
                for l in receive {
                    unsafe { lean_dec({ l }.0) };
                }
                in_use()
            });
            s.spawn(move || unsafe {
                for _ in 0..20 {
                    let l = list(100_000);
                    lean_mark_mt(l);
                    send.send(SendObj(l)).expect("the other thread receives");
                }
            });
            let held = join(frees);
            assert!(held <= before + 16 * MIB, "{} MB held", (held - before) / MIB);
        });
    });
}

/// TEST0430: heartbeats count the small objects of a thread, and nothing else
#[test]
fn test0430_heartbeats_count_small_objects() {
    alone(|| {
        let other = |ready: Receiver<()>| {
            ready.recv().expect("sent below");
            heap::heartbeats()
        };
        on_a_thread(|| unsafe {
            let start = heap::heartbeats();
            // More bytes than the thread counts in one go, freed and kept.
            for _ in 0..300 {
                lean_dec(list(10_000));
            }
            assert_eq!(heap::heartbeats() - start, 3_000_000);
            lean_dec(lean_alloc_array(0, 10));
            assert_eq!(heap::heartbeats() - start, 3_000_000, "an array is not counted");
            heap::set_heartbeats(5);
            lean_dec(list(3));
            assert_eq!(heap::heartbeats(), 8);
            let (send, ready) = channel();
            send.send(()).expect("received below");
            assert_eq!(on_a_thread(|| other(ready)), 0, "another thread counts its own");
        });
    });
}

/// TEST0431: a child process that forks while other threads allocate can allocate as well
#[test]
#[cfg(unix)]
fn test0431_a_forked_child_can_allocate() {
    alone(|| {
        let stop = std::sync::atomic::AtomicBool::new(false);
        std::thread::scope(|s| {
            let others = [(); 3].map(|_| {
                s.spawn(|| unsafe {
                    // Lists beyond a thread's share, so that it goes to the store all the time.
                    while !stop.load(std::sync::atomic::Ordering::Relaxed) {
                        lean_dec(list(400_000));
                    }
                })
            });
            for _ in 0..50 {
                unsafe {
                    let child = libc::fork();
                    assert!(child >= 0, "fork");
                    if child == 0 {
                        // A child that waits for a lock nobody holds is ended by the alarm.
                        libc::alarm(20);
                        let l = list(100_000);
                        let right = lean_unbox(lean_ctor_get(l, 0)) == 99_999;
                        lean_dec(l);
                        libc::_exit(if right { 0 } else { 1 });
                    }
                    let mut status = 0;
                    assert_eq!(libc::waitpid(child, &mut status, 0), child);
                    assert!(libc::WIFEXITED(status) && libc::WEXITSTATUS(status) == 0, "the child ended with {status}");
                }
            }
            stop.store(true, std::sync::atomic::Ordering::Relaxed);
            others.into_iter().for_each(join);
        });
    });
}

/// TEST0432: memory freed in one size serves another, also where the system takes none back
#[test]
#[cfg(not(lungo_system_allocator))]
fn test0432_memory_freed_in_one_size_serves_another() {
    alone(|| {
        let before = mapped();
        unsafe {
            // 48 MB at a time, each time in objects of another size.
            for fields in [2usize, 5, 1, 30, 9, 62] {
                let size = (8 + size_of::<Obj>() * fields).next_multiple_of(8);
                let chain = (0..48 * MIB / size).fold(lean_box(0), |next, i| {
                    let o = lean_alloc_ctor(0, fields as u32, 0);
                    (0..fields as u32).for_each(|f| lean_ctor_set(o, f, lean_box(i)));
                    lean_ctor_set(o, 0, next);
                    o
                });
                lean_dec(chain);
                let most = before + 48 * MIB + 24 * MIB;
                assert!(mapped() <= most, "{} MB after objects of {size} bytes", (mapped() - before) / MIB);
            }
        }
    });
}

/// TEST0460: the main thread of a program leaves its blocks to the next thread that starts, in every size,
/// and programs run one after the other in one process take no more memory than one of them
#[test]
fn test0460_a_programs_main_thread_leaves_its_blocks_to_the_next() {
    alone(|| {
        let program = || {
            on_a_thread(|| unsafe {
                heap::leave_blocks_to_the_next_thread();
                let made: Vec<Obj> = (0..60_000usize).map(|i| lean_alloc_sarray(1, i % 400, i % 400)).collect();
                let l = list(100_000);
                let first = (made[0].addr(), made[59_999].addr());
                made.into_iter().for_each(|o| lean_dec(o));
                lean_dec(l);
                first
            })
        };
        let first = program();
        let peak = mapped();
        for _ in 0..30 {
            program();
        }
        // A chunk more, where blocks came to lie otherwise; a few MiB for each program would be far above.
        assert!(mapped() <= peak + 4 * MIB, "{peak} bytes for one program became {}", mapped());
        // The next thread finds blocks that the last program freed, and blocks never overlap.
        on_a_thread(|| unsafe {
            let made: Vec<Obj> = (0..60_000usize).map(|i| lean_alloc_sarray(1, i % 400, i % 400)).collect();
            let mut places: Vec<(usize, usize)> =
                made.iter().enumerate().map(|(i, o)| (o.addr(), 24 + i % 400)).collect();
            places.sort_unstable();
            assert!(places.windows(2).all(|w| w[0].0 + w[0].1 <= w[1].0), "two blocks overlap");
            made.into_iter().for_each(|o| lean_dec(o));
        });
        assert!(first.0 != first.1);
        assert!(in_use() <= MIB, "a thread that is no program's main gives everything back: {}", in_use());
    });
}
