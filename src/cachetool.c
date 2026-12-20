// cachetool: work with Dota 2's MoltenVK pipeline cache blobs in a process that is NOT the game.
// It loads the game's own libMoltenVK.dylib, so the data format and cache identity are the game's.
//
//   cachetool devices                          list the GPUs the game's MoltenVK reports, in its order, and
//                                              the one this tool (and the app's replays) use: "chosen=<index>"
//   cachetool info  <blob>                     print the cache header
//   cachetool check <blob>                     exit 0 if the blob's header matches this Mac's
//                                              GPU and MoltenVK (what the game checks), 1 if not
//   cachetool merge <out.blob> <in.blob>...    maintainers only (the app does not use it): load every
//                                              input into a VkPipelineCache, merge them
//                                              (vkMergePipelineCaches) and write the result
//   cachetool prime <blob>                     load the blob and write nothing: every MSL entry is
//                                              compiled into Apple's library cache. Run from a path
//                                              as long as the game's (the app's rebuild does that),
//                                              the entries are the ones the game reads at its start
//                                              (docs/FINDINGS.md, 2026-11-24).
//
// Loading a blob makes MoltenVK compile every cached MSL source into a Metal library, so `merge`
// also exercises Apple's Metal compiler for all entries (see docs/shader-cache.md).
//
// GPU choice (Intel port): a Mac with two GPUs (a MacBook Pro with Intel UHD + AMD Radeon) has two Vulkan devices.
// The cache header carries the vendor and device ID, so a blob built on the wrong GPU is rejected by the game. The
// device is chosen as: CACHETOOL_DEVICE_INDEX=<n> when set (the app passes the index it chose); otherwise the first
// AMD device (vendor 0x1002), else the first device that is not Intel (0x8086), else device 0. Every run prints the
// chosen device's name; `devices` prints them all.
//
// Exit codes: 0 success (for `check`: match), 1 `check` only: MISMATCH, 2 usage, 3 error (a file
// that cannot be read or written, a Vulkan call that failed).
// Build: make -C src   (x86_64, like the game). Run with DYLD_LIBRARY_PATH=<game>/bin/osx64.
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <vulkan/vulkan.h>

// what = the call that failed, code = its VkResult (0: none, for example "out of memory")
static void die(const char* what, int code) {
    if (code) fprintf(stderr, "cachetool: %s (VkResult %d)\n", what, code);
    else fprintf(stderr, "cachetool: %s\n", what);
    exit(3); // not 1: for `check`, 1 means MISMATCH
}

// a file or system call that failed: the file and the reason
static void dieFile(const char* path, const char* reason) {
    fprintf(stderr, "cachetool: %s: %s\n", path, reason);
    exit(3);
}

static void* readFile(const char* path, size_t* size) {
    FILE* f = fopen(path, "rb");
    if (!f) dieFile(path, strerror(errno));
    if (fseek(f, 0, SEEK_END)) dieFile(path, strerror(errno));
    long end = ftell(f);
    if (end < 0 || fseek(f, 0, SEEK_SET)) dieFile(path, strerror(errno));
    *size = (size_t)end;
    void* data = malloc(*size ? *size : 1);
    if (!data) dieFile(path, "out of memory");
    if (fread(data, 1, *size, f) != *size) dieFile(path, ferror(f) ? strerror(errno) : "short read");
    fclose(f);
    return data;
}

static double now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

static void printHeader(const char* label, const unsigned char* d, size_t size) {
    if (size < 32) { printf("%s: %zu bytes, too small for a cache header\n", label, size); return; }
    uint32_t h[4];
    memcpy(h, d, 16);
    printf("%s: %zu bytes, header_len=%u version=%u vendor=%#x device=%#x uuid=", label, size, h[0], h[1], h[2], h[3]);
    for (int i = 0; i < 16; i++) printf("%02X", d[16 + i]);
    printf("\n");
}

// The device to work on (see "GPU choice" at the top); with `list`, one line per device. Returns its index.
#define MAX_DEVICES 8
static int chooseDevice(VkInstance instance, VkPhysicalDevice* gpu, VkPhysicalDeviceProperties* props, int list) {
    uint32_t count = MAX_DEVICES;
    VkPhysicalDevice gpus[MAX_DEVICES];
    VkResult r = vkEnumeratePhysicalDevices(instance, &count, gpus);
    if (r < 0 || count == 0) die("vkEnumeratePhysicalDevices", r);
    VkPhysicalDeviceProperties all[MAX_DEVICES];
    int amd = -1, notIntel = -1;
    for (uint32_t i = 0; i < count; i++) {
        vkGetPhysicalDeviceProperties(gpus[i], &all[i]);
        if (amd < 0 && all[i].vendorID == 0x1002) amd = (int)i;
        if (notIntel < 0 && all[i].vendorID != 0x8086) notIntel = (int)i;
        if (list) {
            printf("gpu #%u: %s vendor=%#x device=%#x uuid=", i, all[i].deviceName, all[i].vendorID, all[i].deviceID);
            for (int b = 0; b < 16; b++) printf("%02X", all[i].pipelineCacheUUID[b]);
            printf("\n");
        }
    }
    int chosen = amd >= 0 ? amd : notIntel >= 0 ? notIntel : 0;
    const char* forced = getenv("CACHETOOL_DEVICE_INDEX");
    if (forced && *forced) {
        char* end = NULL;
        long i = strtol(forced, &end, 10);
        if (*end || i < 0 || i >= (long)count) {
            fprintf(stderr, "cachetool: CACHETOOL_DEVICE_INDEX=%s is not a device of the %u found\n", forced, count);
            exit(3);
        }
        chosen = (int)i;
    }
    *gpu = gpus[chosen];
    *props = all[chosen];
    return chosen;
}

int main(int argc, char** argv) {
    if (argc == 3 && !strcmp(argv[1], "info")) {
        size_t size;
        unsigned char* data = readFile(argv[2], &size);
        printHeader(argv[2], data, size);
        return 0;
    }
    int listDevices = argc == 2 && !strcmp(argv[1], "devices");
    int check = argc == 3 && !strcmp(argv[1], "check");
    int prime = argc == 3 && !strcmp(argv[1], "prime");
    if (!listDevices && !check && !prime && (argc < 4 || strcmp(argv[1], "merge"))) {
        fprintf(stderr, "usage: cachetool devices | info <blob> | check <blob> | prime <blob> | merge <out.blob> <in.blob>...\n");
        return 2;
    }

    VkApplicationInfo app = { .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO, .apiVersion = VK_API_VERSION_1_1 };
    VkInstanceCreateInfo ici = { .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO, .pApplicationInfo = &app };
    VkInstance instance;
    VkResult r = vkCreateInstance(&ici, NULL, &instance);
    if (r) die("vkCreateInstance", r);
    VkPhysicalDevice gpu;
    VkPhysicalDeviceProperties props;
    int chosen = chooseDevice(instance, &gpu, &props, listDevices);
    printf("device: #%d %s vendor=%#x device=%#x uuid=", chosen, props.deviceName, props.vendorID, props.deviceID);
    for (int i = 0; i < 16; i++) printf("%02X", props.pipelineCacheUUID[i]);
    printf("\n");
    if (listDevices) { printf("chosen=%d\n", chosen); return 0; }
    if (check) { // same fields the game compares before it uses a blob
        size_t size;
        unsigned char* data = readFile(argv[2], &size);
        uint32_t h[4] = { 0 };
        if (size >= 32) memcpy(h, data, 16);
        int ok = size >= 32 && h[0] == 32 && h[1] == 1 && h[2] == props.vendorID && h[3] == props.deviceID &&
                 !memcmp(data + 16, props.pipelineCacheUUID, 16);
        printHeader(argv[2], data, size);
        printf("%s\n", ok ? "match" : "MISMATCH");
        return ok ? 0 : 1;
    }
    float priority = 1;
    VkDeviceQueueCreateInfo qci = { .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO, .queueCount = 1, .pQueuePriorities = &priority };
    VkDeviceCreateInfo dci = { .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO, .queueCreateInfoCount = 1, .pQueueCreateInfos = &qci };
    VkDevice device;
    r = vkCreateDevice(gpu, &dci, NULL, &device);
    if (r) die("vkCreateDevice", r);

    int first = prime ? 2 : 3, inputs = argc - first;
    VkPipelineCache* caches = calloc((size_t)inputs, sizeof *caches);
    if (!caches) die("out of memory", 0);
    for (int i = 0; i < inputs; i++) {
        size_t size;
        unsigned char* data = readFile(argv[first + i], &size);
        printHeader(argv[first + i], data, size);
        VkPipelineCacheCreateInfo pci = { .sType = VK_STRUCTURE_TYPE_PIPELINE_CACHE_CREATE_INFO, .initialDataSize = size, .pInitialData = data };
        double start = now();
        r = vkCreatePipelineCache(device, &pci, NULL, &caches[i]);
        if (r) die("vkCreatePipelineCache", r);
        size_t loaded = 0;
        vkGetPipelineCacheData(device, caches[i], &loaded, NULL);
        printf("  loaded in %.2f s, re-serializes to %zu bytes\n", now() - start, loaded);
        free(data);
    }
    if (prime) return 0;
    if (inputs > 1) {
        r = vkMergePipelineCaches(device, caches[0], (uint32_t)inputs - 1, caches + 1);
        if (r) die("vkMergePipelineCaches", r);
    }
    size_t size = 0;
    r = vkGetPipelineCacheData(device, caches[0], &size, NULL);
    if (r) die("vkGetPipelineCacheData size", r);
    void* out = malloc(size);
    if (!out) die("out of memory", 0);
    r = vkGetPipelineCacheData(device, caches[0], &size, out);
    if (r) die("vkGetPipelineCacheData", r);
    FILE* f = fopen(argv[2], "wb");
    if (!f || fwrite(out, 1, size, f) != size || fclose(f)) dieFile(argv[2], strerror(errno));
    printHeader(argv[2], out, size);
    return 0;
}
