using RevAMPed;

internal static class QueueUndoChecks
{
    private static void Require(bool condition) { if (!condition) throw new InvalidOperationException(); }

    internal static async Task Run(Func<string, Action, Task> check, ListeningQueue initial)
    {
        var first = initial.Entries[0];
        var repeat = initial.Entries[2];
        var selected = new HashSet<Guid> { repeat.Id };
        var old = initial with { PositionMs = 1200, ResumeFingerprint = "before" };
        var moved = old.MoveUpcoming(selected, -1);

        foreach (var automatic in new[] { true, false })
            await check("queue.undo." + (automatic ? "auto-advance-repeat" : "select-repeat"), () =>
            {
                Require(first.TrackID == "t01" && first.TrackID == repeat.TrackID && first.Id != repeat.Id);
                Require(moved.Upcoming.First() == repeat && moved.Current == first);
                var edits = new QueueEdits();
                edits.Edited(old, moved);
                var next = automatic ? moved.Advance(1, completed: true)! : moved.Jump(repeat.Id);
                edits.Navigated(next);
                var checkpoint = next with { PositionMs = 4250, ResumeFingerprint = "active" };
                var meter = new ListenMeter();
                var binding = new PlaybackGeneration();
                var ticket = binding.Bind(checkpoint.CurrentID);
                for (int t = 0; t <= checkpoint.PositionMs; t += 250)
                    Require(!meter.Observe(checkpoint.Current!.Id, true, t, 12000, t));

                var restored = edits.Restore(checkpoint)!;
                restored.Validate();
                Require(restored.Entries.SequenceEqual(old.Entries) && restored.Current == repeat &&
                    restored.Index == 2 && restored.PositionMs == 4250 && restored.ResumeFingerprint == "active");
                Require(binding.Accept(ticket, restored.Current!.Id) && !binding.Accept(ticket, first.Id));
                for (int t = 4500; t <= 6500; t += 250)
                    Require(meter.Observe(restored.Current!.Id, true, t, 12000, t) == (t == 6000));
                // The edit remains available until its save actually succeeds.
                Require(edits.Restore(checkpoint) == restored);
                edits.Clear();
                Require(!edits.Available && edits.Restore(checkpoint) == null);
            });

        await check("queue.undo.expire-on-inserted-occurrence-even-if-track-repeats", () =>
        {
            var edits = new QueueEdits();
            var added = old.Enqueue([first.TrackID], Placement.Next);
            edits.Edited(old, added);
            Require(edits.Restore(added)!.Entries.SequenceEqual(old.Entries));
            var inserted = added.Advance(1)!;
            Require(inserted.Current!.TrackID == first.TrackID && inserted.Current.Id != first.Id);
            edits.Navigated(inserted);
            Require(!edits.Available && edits.Restore(inserted) == null);
            edits.Navigated(inserted.Advance(1)!);
            Require(!edits.Available);
            edits.Edited(old, old.Enqueue([first.TrackID], Placement.Now));
            Require(!edits.Available);
            edits.Edited(new ListeningQueue(), new ListeningQueue().Enqueue(["t02"], Placement.End));
            Require(!edits.Available);
        });

        await check("queue.undo.clear-or-mismatched-active-recording", () =>
        {
            var edits = new QueueEdits();
            edits.Edited(old, moved);
            edits.Clear();
            Require(!edits.Available && edits.Restore(moved) == null);
            edits.Edited(old, moved);
            var different = moved with { Entries = [first with { TrackID = "t02" }, .. moved.Upcoming] };
            Require(edits.Restore(different) == null && !edits.Available);
        });

        await check("queue.undo.no-op-and-order-modes", () =>
        {
            var edits = new QueueEdits();
            var shuffled = old.Shuffle(new Random(18));
            var active = shuffled.Advance(1)! with { PositionMs = 6750, ResumeFingerprint = "live" };
            edits.Edited(old, shuffled);
            edits.Navigated(active);
            edits.Edited(active, active.MoveUpcoming(new HashSet<Guid>(), -1));
            var restored = edits.Restore(active)!;
            Require(restored.BeforeShuffle == null && restored.Entries.SequenceEqual(old.Entries) &&
                restored.Current == active.Current && restored.PositionMs == 6750 && restored.ResumeFingerprint == "live");
            var without = active.RemoveUpcoming(active.Upcoming.Select(x => x.Id).ToHashSet());
            edits.Edited(active, without);
            var complete = edits.Restore(without)!;
            complete.Validate();
            Require(complete == active);
        });
    }
}
