#include <whisper/whisper.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <limits>
#include <string>
#include <vector>

// The decoder writes little-endian 16 kHz mono float PCM.
constexpr int rate = 16000;
constexpr int block = 180 * rate;
struct Progress { long long offset, total; int count, last = -1; };

static void report(whisper_context *, whisper_state *, int pct, void *data) {
    auto &p = *static_cast<Progress *>(data);
    const int value = static_cast<int>((p.offset * 100 + 1LL * pct * p.count) / p.total);
    if (value != p.last) {
        std::cout << "P\t" << value << std::endl;
        p.last = value;
    }
}

// Cut long files at a quiet point in the last ten seconds of each block.
static int boundary(const std::vector<float> &audio) {
    constexpr int window = rate / 5;
    double lowest = std::numeric_limits<double>::max();
    int cut = block;
    for (int i = block - 10 * rate; i + window <= block; i += window / 2) {
        double energy = 0;
        for (int j = i; j < i + window; ++j) energy += audio[j] * audio[j];
        if (energy < lowest) { lowest = energy; cut = i + window / 2; }
    }
    return cut;
}

// A single gain per recognition block preserves pauses and relative speaker levels.
static void liftQuietAudio(std::vector<float> &samples, int count) {
    double energy = 0;
    float peak = 0;
    int quietSamples = 0;
    for (int i = 0; i < count; ++i) {
        const float value = samples[i];
        energy += double(value) * value;
        peak = std::max(peak, std::abs(value));
        quietSamples = std::abs(value) < 0.01f ? quietSamples + 1 : 0;
        if (quietSamples >= 15 * rate) return;
    }
    const double rms = std::sqrt(energy / count);
    if (rms < 0.0025 || peak == 0) return;
    // Target -23 dBFS RMS, with at most +8 dB gain and -1 dBFS peak.
    const double gain = std::min({2.511886, 0.070795 / rms, 0.891251 / peak});
    if (gain > 1) for (int i = 0; i < count; ++i) samples[i] *= gain;
}

int main(int argc, char **argv) {
    if (argc < 3) return 2;
    bool useCPU = false;
    bool boostQuiet = false;
    for (int i = 3; i < argc; ++i) {
        const std::string arg = argv[i];
        if (arg == "--cpu") useCPU = true;
        else if (arg == "--boost-quiet") boostQuiet = true;
        else return 2;
    }
    std::ifstream pcm(argv[2], std::ios::binary | std::ios::ate);
    const long long bytes = pcm.tellg();
    if (bytes <= 0 || bytes % sizeof(float) != 0) return 3;
    const long long total = bytes / sizeof(float);
    auto options = whisper_context_default_params();
    if (useCPU) options.use_gpu = false;
    auto *ctx = whisper_init_from_file_with_params(argv[1], options);
    if (!ctx && options.use_gpu) {
        options.use_gpu = false;
        ctx = whisper_init_from_file_with_params(argv[1], options);
    }
    if (!ctx) return 4;
    auto params = whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH);
    params.language = "ru";
    params.translate = false;
    params.n_threads = 4;
    params.no_context = true;
    params.print_progress = params.print_realtime = params.print_timestamps = false;
    params.suppress_nst = true;
    std::vector<float> samples(block);
    Progress p{0, total, 0};
    params.progress_callback = report;
    params.progress_callback_user_data = &p;
    int status = 0;
    while (p.offset < total) {
        p.count = static_cast<int>(std::min<long long>(block, total - p.offset));
        pcm.seekg(p.offset * sizeof(float));
        if (!pcm.read(reinterpret_cast<char *>(samples.data()), p.count * sizeof(float))) { status = 3; break; }
        if (total - p.offset > block) p.count = boundary(samples);
        if (boostQuiet) liftQuietAudio(samples, p.count);
        if (whisper_full(ctx, params, samples.data(), p.count) != 0) { status = 5; break; }
        for (int i = 0; i < whisper_full_n_segments(ctx); ++i) {
            std::string text = whisper_full_get_segment_text(ctx, i);
            for (auto &c : text) if (c == '\n' || c == '\r' || c == '\t') c = ' ';
            auto start = p.offset / 160 + whisper_full_get_segment_t0(ctx, i);
            auto end = std::min((p.offset + p.count + 159) / 160,
                                p.offset / 160 + whisper_full_get_segment_t1(ctx, i));
            std::cout << "S\t" << start << "\t" << end << "\t" << text << std::endl;
        }
        p.offset += p.count;
    }
    whisper_free(ctx);
    return status;
}
