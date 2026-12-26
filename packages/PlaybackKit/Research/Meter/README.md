# Concurrent meter publication probe

Run `bash packages/PlaybackKit/Research/Meter/run_probe.sh` from the repository.
Set `REVAMPED_METER_TSAN=1` for the same production C implementation under Thread Sanitizer.
The probe never opens an audio device and removes its temporary executable on exit.

Two stages each prepare and process 250,000 generated constant PCM blocks on one
pthread while two reader pthreads request snapshots. RMS, peak, sample rate and channel count encode
the same block identity. Accepted snapshots must match all fields; unavailable
snapshots must be entirely empty. In the second stage one reader repeatedly disables/re-enables
metering on its own thread, checking immediate disabled results. Every reader must
observe available snapshots. The single producer matches the implementation's
serialized prepare/process/unprepare requirement. The SDK documents the lifecycle
order; process-versus-process serialization remains an audio callback assumption,
also required by the filter banks. Production creates one private state and one
tap per player item; never attach a state to concurrent players or call manual
processing while it is attached. This test does not exercise concurrent writers.

The C-memory-model argument is separate from this stress test. The first acquire
sequence read observes a completed even publication and prevents older payload
loads. If any relaxed payload load observes a newer publication, that writer's
release fence synchronizes with the reader's acquire fence through that payload
atomic. The writer's preceding odd sequence increment therefore happens before
the final sequence read, so it cannot return the old even sequence. Accepted
equal even reads contain one coherent publication (excluding full 64-bit wrap).
Payload fields are atomic, so speculative reads during a rejected publication
remain data-race-free. Three attempts bound the reader; it returns unavailable
instead of waiting on the real-time producer.

Enable/disable and normal UI reads are serialized on MainActor. After a toggle
returns, its epoch increment happens before subsequent reads on that actor;
in-flight publications carrying an old epoch are rejected. Repeated requests for
the same enabled state do not invalidate a fresh snapshot.

Passing stress or Thread Sanitizer alone cannot prove correctness on all hardware.
The ordering argument and single-writer contract remain required. This probe says
nothing about physical output fidelity or energy consumption.
