package dev.revamped;

import android.content.Intent;
import android.os.Looper;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.*;
import org.robolectric.android.controller.ActivityController;
import org.robolectric.annotation.*;
import java.nio.file.*;
import java.util.concurrent.TimeUnit;

import static org.junit.Assert.*;
import static org.robolectric.Shadows.shadowOf;
import static dev.revamped.ActivityJourneyTest.find;

/** Launcher coverage. A fresh storage reader models a cold process without killing Android. */
@RunWith(RobolectricTestRunner.class)
@Config(sdk = 35, application = RevAMPed.class, qualifiers = "w393dp-h852dp-port-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
public class ActivityPrivacyTest {
    private final ActivityJourneyTest ui = new ActivityJourneyTest();

    private ActivityController<MainActivity> launch() throws Exception {
        ActivityController<MainActivity> controller = Robolectric.buildActivity(MainActivity.class,
                new Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)).setup();
        ui.activity = controller.get();
        ui.app = (RevAMPed)ui.activity.getApplication();
        ui.settle();
        ui.tap("Settings");
        return controller;
    }
    private void optIn() throws Exception {
        ui.tap("Listening history");
        ui.confirmDialog();
        ui.settle();
        assertTrue(ui.app.library.history.enabled());
        assertTrue(ui.app.vault.load(ui.app.library.study).history.enabled());
    }
    private Vault coldReader() throws Exception {
        return new Vault(ui.app.vault.root, ui.app.vault.cache, DiscoveryTest.study());
    }
    private void failedSave() throws Exception {
        ui.app.io.submit(() -> {}).get(15, TimeUnit.SECONDS);
        shadowOf(Looper.getMainLooper()).idle();
        assertTrue(ui.app.writeFailed);
        assertFalse(ui.app.library.history.enabled());
        assertNotNull(find(ui.root(), "Changes aren’t saved"));
        assertNotNull(find(ui.root(), "History is paused and stays off after restart. Free up space and tap to retry."));
    }
    private void simulateOutage(boolean allMetadata, boolean firstEnable) throws Exception {
        Vault storage = ui.app.vault;
        Path target = allMetadata ? storage.root.toPath() : storage.metadata(false).toPath();
        Path held = target.resolveSibling("synthetic-held");
        if (!Files.exists(target)) storage.save(ui.app.library);
        Files.move(target, held);
        if (allMetadata) Files.createFile(target);
        else Files.createDirectory(target);
        try {
            ui.tap("Listening history");
            if (firstEnable) ui.confirmDialog();
            failedSave();
            if (allMetadata && !firstEnable) {
                ui.shot(ui.activity.largeText ? "26-large-text-save-paused" : "24-synthetic-save-paused");
                android.graphics.Rect shown = new android.graphics.Rect();
                assertTrue(find(ui.root(), "Changes aren’t saved").getGlobalVisibleRect(shown));
            }
        } finally {
            Files.deleteIfExists(target);
            Files.move(held, target);
        }
        assertFalse(storage.load(false).history.enabled());
        assertFalse(coldReader().load(false).history.enabled());
        ui.tap("Changes aren’t saved");
        ui.settle();
        assertNull(find(ui.root(), "Changes aren’t saved"));
        assertFalse(storage.load(false).history.enabled());
        assertFalse(coldReader().load(false).history.enabled());
    }
    @Test public void optOutStaysPausedWhenManifestOrWholeLibraryCannotBeWritten() throws Exception {
        try (ActivityController<MainActivity> controller = launch()) {
            optIn();
            simulateOutage(false, false);
            optIn();
            simulateOutage(true, false);
            simulateOutage(true, true);
        }
    }
    @Test @Config(qualifiers = "w320dp-h640dp-port-mdpi")
    public void saveFailureRemainsReachableWithLargeType() throws Exception {
        RuntimeEnvironment.setFontScale(1.6f);
        try (ActivityController<MainActivity> controller = launch()) {
            assertTrue(ui.activity.largeText);
            optIn();
            ui.shot("26a-large-text-history");
            android.view.View parent = find(ui.root(), "Listening history");
            while (!(parent instanceof android.widget.ScrollView)) parent = (android.view.View)parent.getParent();
            parent.scrollTo(0, Integer.MAX_VALUE);
            assertTrue(parent.getScrollY() > 0);
            simulateOutage(true, false);
        } finally { RuntimeEnvironment.setFontScale(1f); }
    }
    @Test public void processConsentIsSourceSpecificAndLegacySnapshotsCannotReenableIt() throws Exception {
        try (ActivityController<MainActivity> controller = launch()) {
            optIn();
            Vault storage = ui.app.vault;
            Path file = storage.metadata(false).toPath();
            JSONObject snapshot = new JSONObject(Files.readString(file));
            assertFalse(snapshot.getJSONObject("localHistory").has("enabled"));
            snapshot.getJSONObject("localHistory").put("enabled", true);
            Files.writeString(file, snapshot.toString());
            assertFalse(coldReader().load(false).history.enabled());
            assertFalse(storage.load(true).history.enabled());
            ui.tap("Explore the study");
            ui.settle();
            assertTrue(ui.app.library.study);
            assertFalse(ui.app.library.history.enabled());
            ui.tap("Settings");
            ui.tap("Return to device library");
            ui.settle();
            assertFalse(ui.app.library.study);
            assertTrue(ui.app.library.history.enabled());
            assertFalse(coldReader().load(false).history.enabled());
        }
    }
}
