package dev.revamped;

import android.media.audiofx.AudioEffect;
import android.media.audiofx.DynamicsProcessing;
import android.media.audiofx.DynamicsProcessing.*;
import static dev.revamped.ToneBook.*;
import static dev.revamped.SoundEngine.Frame;

/** Native per-session processor. Unknown topologies or changed values fail closed to bypass. */
final class AndroidToneEffect implements SoundEngine.Port {
    private final DynamicsProcessing effect;
    private float input;
    private boolean running;
    private volatile boolean retired;

    AndroidToneEffect(int session, Runnable lost) {
        if (session <= 0) throw new IllegalArgumentException();
        effect = new DynamicsProcessing(0, session, configuration(new Frame(NEUTRAL, 0)));
        try {
            require(effect.hasControl() && !effect.getEnabled());
            require(effect.getChannelCount() == 1 || effect.getChannelCount() == 2);
            effect.setControlStatusListener((ignored, owns) -> { if (!owns && !retired) lost.run(); });
            effect.setEnableStatusListener((ignored, enabled) -> { if (!enabled && !retired) lost.run(); });
        } catch (RuntimeException | LinkageError unsupported) {
            close();
            throw unsupported;
        }
    }
    static Config configuration(Frame requested) {
        return new Config.Builder(DynamicsProcessing.VARIANT_FAVOR_FREQUENCY_RESOLUTION, 2,
                true, HZ.length, false, 0, false, 0, false)
                .setInputGainAllChannelsTo(requested.input)
                .setPreEqAllChannelsTo(bands(requested)).build();
    }
    private static Eq bands(Frame frame) {
        Eq result = new Eq(true, true, HZ.length);
        for (int i = 0; i < HZ.length; i++) result.setBand(i, new EqBand(true, EDGE[i], frame.gain[i]));
        return result;
    }
    private static void require(boolean ok) { if (!ok) throw new IllegalStateException("Effect not confirmed"); }
    static void verify(Config config, int channels, Frame expected) {
        require(channels == 1 || channels == 2);
        require(config.isPreEqInUse() && config.getPreEqBandCount() == HZ.length &&
                !config.isMbcInUse() && !config.isLimiterInUse() && !config.isPostEqInUse());
        for (int ch = 0; ch < channels; ch++) {
            require(Math.abs(config.getInputGainByChannelIndex(ch) - expected.input) < 0.05f);
            Eq actual = config.getPreEqByChannelIndex(ch);
            require(actual.isEnabled() && actual.isInUse() && actual.getBandCount() == HZ.length);
            for (int i = 0; i < HZ.length; i++) {
                EqBand band = actual.getBand(i);
                require(band.isEnabled() && Math.abs(band.getGain() - expected.gain[i]) < 0.05f &&
                        Math.abs(band.getCutoffFrequency() - EDGE[i]) < 0.5f);
            }
        }
    }
    @Override public void apply(Frame target, boolean verify) {
        require(effect.hasControl());
        // Attenuate before increasing a band. Restore gain only after cutting it.
        if (target.input < input) effect.setInputGainAllChannelsTo(target.input);
        effect.setPreEqAllChannelsTo(bands(target));
        if (target.input > input) effect.setInputGainAllChannelsTo(target.input);
        input = target.input;
        if (!running) {
            verify(effect.getConfig(), effect.getChannelCount(), target);
            require(effect.setEnabled(true) == AudioEffect.SUCCESS);
            running = true;
        }
        if (verify) verify(effect.getConfig(), effect.getChannelCount(), target);
        require(effect.hasControl() && effect.getEnabled());
    }
    @Override public void close() {
        retired = true;
        try {
            if (running && effect.hasControl()) effect.setEnabled(false);
        } finally { effect.release(); }
    }
}
