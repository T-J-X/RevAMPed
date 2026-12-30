/* The header is extracted from the patched command being built for this test.
 * Only in-memory stream descriptions are used. No decoder is linked here. */
#include <stdint.h>
#include <stdio.h>
#include "libavformat/avformat.h"
#include "studied_policy.h"

#define CHECK(expression) do { if (!(expression)) return 1; } while (0)

int main(void)
{
    uint8_t pixel = 0;
    AVCodecParameters audio = { .codec_type = AVMEDIA_TYPE_AUDIO };
    AVCodecParameters video = { .codec_type = AVMEDIA_TYPE_VIDEO };
    AVStream song = { .codecpar = &audio };
    AVStream other = { .codecpar = &audio };
    AVStream cover = { .codecpar = &video, .disposition = AV_DISPOSITION_ATTACHED_PIC,
                       .attached_pic = { .data = &pixel, .size = 1 } };
    AVStream *streams[] = { &song, &cover, &other };
    AVIOContext io = { .seekable = AVIO_SEEKABLE_NORMAL };
    AVFormatContext input = { .streams = streams, .pb = &io };
    static const struct { int rate, samples, packets; } expected[] = {
        { 48000, 1152, 12 }, { 44100, 1152, 11 }, { 32000, 1152, 8 },
        { 24000, 576, 258 }, { 22050, 576, 88 }, { 16000, 576, 23 },
        { 12000, 576, 14 }, { 11025, 576, 12 }, { 8000, 576, 9 }
    };

    CHECK(!single_audio_program(&input));
    input.nb_streams = 1;
    CHECK(single_audio_program(&input) == &song);
    input.pb = NULL;
    CHECK(!single_audio_program(&input));
    input.pb = &io;
    io.seekable = 0;
    CHECK(!single_audio_program(&input));
    io.seekable = AVIO_SEEKABLE_TIME;
    CHECK(!single_audio_program(&input));
    io.seekable = AVIO_SEEKABLE_NORMAL | AVIO_SEEKABLE_TIME;
    CHECK(single_audio_program(&input) == &song);
    input.flags = AVFMT_FLAG_FAST_SEEK;
    CHECK(!single_audio_program(&input));
    input.flags = 0;
    input.nb_streams = 2;
    CHECK(single_audio_program(&input) == &song);
    input.nb_streams = 3;
    CHECK(!single_audio_program(&input));
    streams[0] = &cover;
    streams[1] = &song;
    input.nb_streams = 1;
    CHECK(!single_audio_program(&input));
    input.nb_streams = 2;
    CHECK(single_audio_program(&input) == &song);
    input.nb_programs = 2;
    CHECK(!single_audio_program(&input));
    input.nb_programs = 0;
    cover.disposition |= AV_DISPOSITION_TIMED_THUMBNAILS;
    CHECK(!single_audio_program(&input));
    cover.disposition = 0;
    CHECK(!single_audio_program(&input));
    cover.disposition = AV_DISPOSITION_ATTACHED_PIC;
    cover.attached_pic.size = 0;
    CHECK(!single_audio_program(&input));
    cover.attached_pic.size = 1;
    cover.attached_pic.data = NULL;
    CHECK(!single_audio_program(&input));
    cover.attached_pic.data = &pixel;
    video.codec_type = AVMEDIA_TYPE_SUBTITLE;
    CHECK(!single_audio_program(&input));
    streams[0] = &other;
    CHECK(!single_audio_program(&input));

    for (unsigned i = 0; i < sizeof(expected) / sizeof(expected[0]); ++i) {
        audio.sample_rate = expected[i].rate;
        audio.frame_size = expected[i].samples;
        CHECK(layer3_history(&audio) == (int64_t)expected[i].samples * expected[i].packets);
        audio.frame_size = 0;
        CHECK(!layer3_history(&audio));
    }
    audio.frame_size = 1152;
    audio.sample_rate = 0;
    CHECK(!layer3_history(&audio));
    audio.sample_rate = 96000;
    CHECK(!layer3_history(&audio));
    CHECK(earlier_anchor(-32000, 0) == -32000);
    CHECK(earlier_anchor(0, -21000) == -21000);
    CHECK(earlier_anchor(-16000, -21000) == -21000);
    CHECK(earlier_anchor(-4000, -3999) == -4000);
    CHECK(earlier_anchor(2400, 2401) == 2400);
    CHECK(earlier_anchor(2400, 2400) == 2400);
    CHECK(earlier_anchor(2400, 2399) == 2399);
    CHECK(earlier_anchor(2400, AV_NOPTS_VALUE) == 2400);
    CHECK(earlier_anchor(AV_NOPTS_VALUE, -16000) == AV_NOPTS_VALUE);
    CHECK(earlier_anchor(INT64_MAX, INT64_MIN + 1) == INT64_MIN + 1);
    puts("PASS 13 layouts, 5 input modes, 20 MPEG history and 10 timestamp checks");
    return 0;
}
