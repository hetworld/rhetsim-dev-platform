// K230 AI still-image harness (K3.3).
//
// Runs as an RT-Smart user program on the big core: loads the nncase K230
// kmodel through the vendor runtime, feeds it a deterministic tensor (or
// the AI2D output in the full path), runs the model and prints markers the
// host test script uses to dump and compare the tensors.
//
// The runtime allocates shared tensors through the vendor MMZ API; the
// harness replaces it with mmz_shim.c so the KPU sees the same physical
// bytes the CPU writes.
//
// The input and output tensors are also copied into a fixed physical
// scratch window (mmz_shim_scratch_base()) with a small header, so the
// simulator's --dump-mem-bin can export them from a known address:
//
//   struct kai_header { u32 magic; u32 version; u32 count; u32 data_offset;
//                       u32 total; u32 reserved[3]; };                // 32 B
//   struct kai_record { u32 kind; u32 dtype; u32 bytes; u32 offset;
//                       u32 rank; u32 reserved[3]; u32 dims[4]; };   // 48 B
//
// `offset` is relative to the scratch base; kind 0 = input, 1 = output,
// 2 = AI2D output (the --full path).
//
// --frames N (1..16, default 1) runs N inferences in one boot: the AI2D
// source image, builder and input tensors are reused, and every frame
// prints its own AI_IN/AI_AI2D/AI_OUT markers. Only frame 0 writes the
// export scratch, so the single-frame golden is unchanged.
//
// Markers (one per line):
//   AI_BEGIN model=... bytes=... inputs=... outputs=...
//   AI_FRAME <i>                  (only when --frames N > 1)
//   AI_IN  <i> dtype=... bytes=... phys=0x... hash=... shape=n,c,h,w
//   AI_AI2D dtype=... bytes=... phys=0x... hash=... shape=n,c,h,w
//   AI_OUT <i> dtype=... bytes=... phys=0x... hash=... shape=n,c,h,w
//   AI_BIN base=0x... total=... count=...
//   AI_DONE
//
// The physical addresses are guest DDR addresses; the simulator's
// --dump-mem-bin exports those regions for the host comparison.

#include <gsl/gsl-lite.hpp>
#include <nncase/functional/ai2d/ai2d_builder.h>
#include <nncase/runtime/interpreter.h>
#include <nncase/runtime/runtime_tensor.h>

#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include <fstream>
#include <memory>
#include <vector>

#include "mmz_shim.h"

using namespace nncase;
using namespace nncase::runtime;
using namespace nncase::runtime::k230;
using namespace nncase::F::k230;

#define KAI_SCRATCH_MAGIC 0x3149414Bu /* "KAI1" */
#define KAI_SCRATCH_VERSION 1u
#define KAI_DATA_OFFSET 4096u
#define KAI_MAX_RECORDS 64u
#define KAI_MAX_FRAMES 16u

struct kai_header {
    uint32_t magic;
    uint32_t version;
    uint32_t count;
    uint32_t data_offset;
    uint32_t total;
    uint32_t reserved[3];
};

struct kai_record {
    uint32_t kind;
    uint32_t dtype;
    uint32_t bytes;
    uint32_t offset;
    uint32_t rank;
    uint32_t reserved[3];
    uint32_t dims[4];
};

static uint32_t fnv1a(const uint8_t *data, size_t len) {
    uint32_t hash = 2166136261u;
    for (size_t i = 0; i < len; ++i) {
        hash ^= data[i];
        hash *= 16777619u;
    }
    return hash;
}


static void print_tensor(const char *tag, size_t index, typecode_t dtype,
                         gsl::span<const size_t> shape, size_t bytes,
                         unsigned long long phys, uint32_t hash) {
    printf("AI_%s %zu dtype=%u bytes=%zu phys=0x%llx hash=%08x shape=", tag,
           index, static_cast<unsigned>(dtype), bytes, phys, hash);
    for (size_t i = 0; i < shape.size(); ++i)
        printf("%s%zu", i ? "," : "", shape[i]);
    printf("\n");
}

// Copy one tensor into the export scratch and record its descriptor.
static bool scratch_put(std::vector<kai_record> &records, uint32_t &used,
                        uint32_t kind, typecode_t dtype,
                        gsl::span<const size_t> shape, gsl::span<gsl::byte> data,
                        uint8_t *scratch) {
    if (records.size() >= KAI_MAX_RECORDS) {
        printf("AI_ERROR too many tensors\n");
        return false;
    }
    kai_record record = {};
    record.kind = kind;
    record.dtype = static_cast<uint32_t>(dtype);
    record.bytes = static_cast<uint32_t>(data.size());
    record.rank = static_cast<uint32_t>(shape.size());
    for (size_t i = 0; i < shape.size() && i < 4; ++i)
        record.dims[i] = static_cast<uint32_t>(shape[i]);
    if (used + record.bytes > mmz_shim_scratch_size() - KAI_DATA_OFFSET) {
        printf("AI_ERROR scratch exhausted\n");
        return false;
    }
    record.offset = used;
    memcpy(scratch + KAI_DATA_OFFSET + used, data.data(), data.size());
    used += record.bytes;
    records.push_back(record);
    return true;
}

// --full path: build the AI2D pipeline once, using the official demo's
// configuration (tf_bilinear half_pixel, constant pad 70), and fill the
// deterministic 720x1280x3 source image.
static std::unique_ptr<ai2d_builder> ai2d_setup(dims_t out_shape,
                                                runtime_tensor &image) {
    dims_t in_shape{1, 3, 720, 1280};
    ai2d_datatype_t datatype{ai2d_format::NCHW_FMT, ai2d_format::NCHW_FMT,
                             typecode_t::dt_uint8, typecode_t::dt_uint8};
    ai2d_crop_param_t crop{false, 0, 0, 0, 0};
    ai2d_shift_param_t shift{false, 0};
    ai2d_pad_param_t pad{true,
                         {{0, 0}, {0, 0}, {70, 70}, {0, 0}},
                         ai2d_pad_mode::constant,
                         {0, 0, 0}};
    ai2d_resize_param_t resize{true, ai2d_interp_method::tf_bilinear,
                               ai2d_interp_mode::half_pixel};
    ai2d_affine_param_t affine{false};

    std::unique_ptr<ai2d_builder> builder(new ai2d_builder(
        in_shape, out_shape, datatype, crop, shift, pad, resize, affine));
    auto scheduled = builder->build_schedule();
    if (!scheduled.is_ok()) {
        printf("AI_ERROR ai2d schedule\n");
        return nullptr;
    }

    auto created = hrt::create(dt_uint8, in_shape, hrt::pool_shared_first);
    if (!created.is_ok()) {
        printf("AI_ERROR create ai2d input\n");
        return nullptr;
    }
    image = created.unwrap();
    auto mapped_result = hrt::map(image, map_access_t::map_write);
    if (!mapped_result.is_ok()) {
        printf("AI_ERROR map ai2d input\n");
        return nullptr;
    }
    auto mapped = std::move(mapped_result).unwrap();
    auto span = mapped.buffer();
    // Deterministic NCHW pattern: value = (x*3 + y*5 + c*7) & 0xff.
    size_t offset = 0;
    for (size_t c = 0; c < 3; ++c) {
        for (size_t y = 0; y < 720; ++y) {
            for (size_t x = 0; x < 1280; ++x) {
                span[offset++] =
                    static_cast<gsl::byte>((x * 3 + y * 5 + c * 7) & 0xff);
            }
        }
    }
    uint32_t hash =
        fnv1a(reinterpret_cast<const uint8_t *>(span.data()), span.size());
    unsigned long long phys = mmz_shim_phys(span.data());
    print_tensor("AI2D_IN", 0, dt_uint8, in_shape, span.size(), phys, hash);
    auto unmapped = mapped.unmap();
    (void)unmapped;
    return builder;
}

// Run one AI2D invocation into the model input tensor.
static bool ai2d_invoke(ai2d_builder &builder, runtime_tensor &image,
                        runtime_tensor &dst) {
    if (dst.datatype() != dt_uint8) {
        printf("AI_ERROR ai2d dst dtype %u\n",
               static_cast<unsigned>(dst.datatype()));
        return false;
    }
    auto invoked = builder.invoke(image, dst);
    if (!invoked.is_ok()) {
        printf("AI_ERROR ai2d invoke\n");
        return false;
    }
    return true;
}

int main(int argc, char **argv) {
    const char *model_path = "/bin/test.kmodel";
    bool full = false;
    size_t frames = 1;
    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--full") == 0) {
            full = true;
        } else if (strcmp(argv[i], "--kpu-only") == 0) {
            full = false;
        } else if (strcmp(argv[i], "--frames") == 0) {
            if (i + 1 >= argc || sscanf(argv[++i], "%zu", &frames) != 1) {
                printf("AI_ERROR --frames expects a count\n");
                return 1;
            }
        } else if (strncmp(argv[i], "--frames=", 9) == 0) {
            if (sscanf(argv[i] + 9, "%zu", &frames) != 1) {
                printf("AI_ERROR --frames expects a count\n");
                return 1;
            }
        } else {
            model_path = argv[i];
        }
    }
    if (frames == 0 || frames > KAI_MAX_FRAMES) {
        printf("AI_ERROR --frames must be 1..%u\n", KAI_MAX_FRAMES);
        return 1;
    }

    // Load through the stream overload like the official K230 demo app:
    // the runtime then reads the k230 module's text section into a shared
    // (MMZ) buffer whose physical address the KPU can execute from.
    std::ifstream model(model_path, std::ios::binary | std::ios::ate);
    if (!model) {
        printf("AI_ERROR open %s\n", model_path);
        return 1;
    }
    auto model_size = static_cast<size_t>(model.tellg());
    model.seekg(0);

    interpreter interp;
    auto loaded = interp.load_model(model);
    if (!loaded.is_ok()) {
        printf("AI_ERROR load_model\n");
        return 1;
    }
    printf("AI_BEGIN model=%s bytes=%zu inputs=%zu outputs=%zu\n", model_path,
           model_size, interp.inputs_size(), interp.outputs_size());

    uint8_t *scratch = static_cast<uint8_t *>(mmz_shim_scratch_ptr());
    if (!scratch) {
        printf("AI_ERROR scratch map\n");
        return 1;
    }
    std::vector<kai_record> records;
    uint32_t used = 0;

    // Input tensors live across frames; the AI2D source image and builder are
    // built once on frame 0 and reused for the remaining frames.
    std::vector<runtime_tensor> inputs;
    inputs.reserve(interp.inputs_size());
    std::unique_ptr<ai2d_builder> builder;
    runtime_tensor ai2d_image;
    bool ai2d_ready = false;

    for (size_t frame = 0; frame < frames; ++frame) {
        if (frames > 1)
            printf("AI_FRAME %zu\n", frame);

        for (size_t i = 0; i < interp.inputs_size(); ++i) {
            auto desc = interp.input_desc(i);
            auto shape = interp.input_shape(i);
            runtime_tensor tensor;
            if (frame == 0) {
                auto created =
                    hrt::create(desc.datatype, shape, hrt::pool_shared_first);
                if (!created.is_ok()) {
                    printf("AI_ERROR create input %zu\n", i);
                    return 1;
                }
                tensor = created.unwrap();
            } else {
                tensor = inputs[i];
            }
            bool ai2d_out = full && i == 0;
            if (ai2d_out) {
                if (!ai2d_ready) {
                    builder = ai2d_setup(shape, ai2d_image);
                    if (!builder)
                        return 1;
                    ai2d_ready = true;
                }
                if (!ai2d_invoke(*builder, ai2d_image, tensor))
                    return 1;
            }
            auto mapped_result = hrt::map(tensor, map_access_t::map_write);
            if (!mapped_result.is_ok()) {
                printf("AI_ERROR map input %zu\n", i);
                return 1;
            }
            auto mapped = std::move(mapped_result).unwrap();
            auto span = mapped.buffer();
            if (!ai2d_out && frame == 0) {
                if (desc.datatype == dt_float32) {
                    float *values = reinterpret_cast<float *>(span.data());
                    size_t count = span.size() / sizeof(float);
                    for (size_t k = 0; k < count; ++k)
                        values[k] = static_cast<float>(static_cast<int>(k % 256) - 128) / 128.0f;
                } else {
                    for (size_t k = 0; k < span.size(); ++k)
                        span[k] = static_cast<gsl::byte>((k * 7 + 3) & 0xff);
                }
            }
            uint32_t hash =
                fnv1a(reinterpret_cast<const uint8_t *>(span.data()), span.size());
            unsigned long long phys = mmz_shim_phys(span.data());
            print_tensor("IN", i, desc.datatype, shape, span.size(), phys, hash);
            bool stored = true;
            if (frame == 0)
                stored = scratch_put(records, used, 0, desc.datatype, shape,
                                     span, scratch);
            if (ai2d_out) {
                print_tensor("AI2D", i, desc.datatype, shape, span.size(), phys,
                             hash);
                if (frame == 0)
                    stored = stored &&
                             scratch_put(records, used, 2, desc.datatype, shape,
                                         span, scratch);
            }
            auto unmapped = mapped.unmap();
            (void)unmapped;
            if (!stored)
                return 1;
            auto set = interp.input_tensor(i, tensor);
            if (!set.is_ok()) {
                printf("AI_ERROR set input %zu\n", i);
                return 1;
            }
            if (frame == 0)
                inputs.push_back(tensor);
        }

        auto ran = interp.run();
        if (!ran.is_ok()) {
            printf("AI_ERROR run\n");
            return 1;
        }

        for (size_t i = 0; i < interp.outputs_size(); ++i) {
            auto got = interp.output_tensor(i);
            if (!got.is_ok()) {
                printf("AI_ERROR output %zu\n", i);
                return 1;
            }
            auto tensor = got.unwrap();
            auto mapped_result = hrt::map(tensor, map_access_t::map_read);
            if (!mapped_result.is_ok()) {
                printf("AI_ERROR map output %zu\n", i);
                return 1;
            }
            auto mapped = std::move(mapped_result).unwrap();
            auto span = mapped.buffer();
            uint32_t hash =
                fnv1a(reinterpret_cast<const uint8_t *>(span.data()), span.size());
            unsigned long long phys = mmz_shim_phys(span.data());
            print_tensor("OUT", i, tensor.datatype(), tensor.shape(), span.size(),
                         phys, hash);
            bool stored = true;
            if (frame == 0)
                stored = scratch_put(records, used, 1, tensor.datatype(),
                                     tensor.shape(), span, scratch);
            auto unmapped = mapped.unmap();
            (void)unmapped;
            if (!stored)
                return 1;
        }
    }

    kai_header header = {};
    header.magic = KAI_SCRATCH_MAGIC;
    header.version = KAI_SCRATCH_VERSION;
    header.count = static_cast<uint32_t>(records.size());
    header.data_offset = KAI_DATA_OFFSET;
    header.total = KAI_DATA_OFFSET + used;
    memcpy(scratch, &header, sizeof(header));
    memcpy(scratch + sizeof(header), records.data(),
           records.size() * sizeof(kai_record));
    printf("AI_BIN base=0x%llx total=%u count=%zu\n", mmz_shim_scratch_base(),
           header.total, records.size());

    printf("AI_DONE\n");
    return 0;
}
