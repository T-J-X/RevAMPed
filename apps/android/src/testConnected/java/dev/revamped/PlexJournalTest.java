package dev.revamped;

import java.net.URI;
import java.util.*;
import org.junit.Test;

import static dev.revamped.PlexWire.*;
import static org.junit.Assert.*;

/** Hold the accepted response itself so these overlap checks have no scheduling race. */
public class PlexJournalTest {
    private static Response reply(PlexWire wire, Stage stage, Gate gate) throws Exception {
        URI endpoint = stage == Stage.IDENTITY ? URI.create("https://synthetic.invalid:32400/identity") :
                HOME.resolve("/api/v2/user");
        return wire.send(gate, stage, endpoint, "synthetic-client", stage == Stage.IDENTITY ? null :
                SyntheticPlex.PERSON, null);
    }
    @Test public void acceptedResponsesCannotPublishMismatchAfterJournalRotation() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        for (Stage stage : List.of(Stage.IDENTITY, Stage.VERIFY)) {
            Gate gate = new Gate();
            Response stale = reply(f.wire, stage, gate);
            f.wire.reset();
            Response current = reply(f.wire, stage, new Gate());
            List<Receipt> fresh = f.wire.receipts();
            assertEquals(1, fresh.size());
            stale.mismatch();
            assertEquals(fresh, f.wire.receipts());
            gate.retire();
            stale.mismatch();
            assertEquals(fresh, f.wire.receipts());
            current.mismatch();
            Receipt mismatch = f.wire.receipts().get(1);
            assertEquals(Kind.MISMATCH, mismatch.disposition);
            assertEquals(stage, mismatch.stage);
            assertEquals(200, mismatch.status);
        }
    }
    @Test public void retiredValidationCannotPublishEvenBeforeJournalIsCleared() throws Exception {
        SyntheticPlex f = new SyntheticPlex();
        for (Stage stage : List.of(Stage.IDENTITY, Stage.VERIFY)) {
            Gate gate = new Gate();
            Response pending = reply(f.wire, stage, gate);
            gate.retire();
            List<Receipt> baseline = f.wire.receipts();
            pending.mismatch();
            assertEquals(baseline, f.wire.receipts());
        }
    }
    @Test public void activeHomeAndServerMismatchStillExplainRejections() throws Exception {
        SyntheticPlex home = new SyntheticPlex();
        home.verifiedID = "92";
        assertEquals(Kind.MISMATCH, assertThrows(Problem.class, home::profile).kind);
        assertTrue(home.wire.receipts().stream().anyMatch(e ->
                e.stage == Stage.VERIFY && e.disposition == Kind.MISMATCH && e.status == 200));
        SyntheticPlex server = new SyntheticPlex();
        server.machine = "OTHER";
        assertEquals(Kind.MISMATCH, assertThrows(Problem.class, server::server).kind);
        assertTrue(server.wire.receipts().stream().anyMatch(e ->
                e.stage == Stage.IDENTITY && e.disposition == Kind.MISMATCH && e.status == 200));
    }
}
