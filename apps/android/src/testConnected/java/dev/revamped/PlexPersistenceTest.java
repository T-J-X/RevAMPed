package dev.revamped;

import java.io.File;
import java.nio.file.Files;
import org.junit.*;
import org.junit.rules.TemporaryFolder;
import static dev.revamped.PlexWire.*;
import static org.junit.Assert.*;

/** Synthetic account transitions and the real Android adapter's staged file publication. */
public class PlexPersistenceTest {
    @Rule public TemporaryFolder files = new TemporaryFolder();

    @Test public void cancelFirstWriteAndRefreshRestoresOnlyItsOwnPredecessor() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        Gate first = new Gate();
        PlexDevice.Challenge ticket = f.device.begin(first);
        f.committed = first::retire;
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class, () -> f.device.poll(first, ticket)).kind);
        assertFalse(f.saved());

        f.committed = null;
        PlexDevice.Device previous = f.device.poll(f.gate, f.device.begin(f.gate));
        f.now += 7 * 86400;
        Gate refresh = new Gate();
        f.committed = refresh::retire;
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class, () -> f.device.restore(refresh)).kind);
        assertSame(previous, f.open(false));
        f.committed = null;
        PlexDevice.Device current = f.device.restore(new Gate());
        assertNotSame(previous, current);
        assertSame(current, f.open(false));
    }

    @Test public void aNewerSavedAccountSurvivesStaleCompletions() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        Gate signIn = new Gate();
        PlexDevice.Challenge ticket = f.device.begin(signIn);
        PlexDevice.Device winner = f.open(true).authorized("9", "synthetic-other", f.now + 1000);
        f.committed = () -> {
            f.committed = null;
            f.commit(winner);
            signIn.retire();
        };
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class, () -> f.device.poll(signIn, ticket)).kind);
        assertSame(winner, f.open(false));
        PlexDevice.Device older = winner.authorized("7", "synthetic-older", f.now + 500);
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class, () -> f.install(new Gate(), older, older)).kind);
        assertSame(winner, f.open(false));
        f.clear();
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class, () -> f.install(new Gate(), winner, older)).kind);
        assertFalse(f.saved());
    }

    @Test public void storageFailuresDuringFirstSignInAndRefreshDoNotChangeSavedAccess() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        Runnable fail = () -> {
            f.committed = null;
            throw new IllegalStateException("Simulated write failure");
        };
        f.committed = fail;
        PlexDevice.Challenge ticket = f.device.begin(f.gate);
        assertEquals(Kind.STORAGE, assertThrows(Problem.class, () -> f.device.poll(f.gate, ticket)).kind);
        assertFalse(f.saved());
        PlexDevice.Device previous = f.device.poll(f.gate, f.device.begin(f.gate));
        f.committed = fail;
        f.now += 7 * 86400;
        assertEquals(Kind.STORAGE, assertThrows(Problem.class, () -> f.device.restore(f.gate)).kind);
        assertSame(previous, f.open(false));
    }

    @Test public void stagedPublicationDoesNotLeavePendingFilesOrPartiallyReplaceAccount() throws Exception {
        File directory = files.newFolder();
        File destination = new File(directory, "simulation.bin");
        byte[] previous = {1, 2, 3}, next = {4, 5, 6};
        Gate cancelled = new Gate();
        cancelled.retire();
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class,
                () -> AndroidDeviceStore.publish(cancelled, destination, next)).kind);
        assertEquals(0, directory.list().length);
        Files.write(destination.toPath(), previous);
        assertEquals(Kind.CANCELLED, assertThrows(Problem.class,
                () -> AndroidDeviceStore.publish(cancelled, destination, next)).kind);
        assertArrayEquals(previous, Files.readAllBytes(destination.toPath()));
        Gate committed = new Gate();
        AndroidDeviceStore.publish(committed, destination, next);
        committed.retire();
        assertArrayEquals(next, Files.readAllBytes(destination.toPath()));
        assertEquals(1, directory.list().length);
        File unwritable = files.newFolder();
        Files.write(new File(unwritable, "existing").toPath(), previous);
        assertThrows(java.io.IOException.class, () -> AndroidDeviceStore.publish(new Gate(), unwritable, next));
        assertArrayEquals(previous, Files.readAllBytes(new File(unwritable, "existing").toPath()));
    }
}
