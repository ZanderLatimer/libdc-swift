/*
 * A coverage-guided fuzzer for libdivecomputer's dive parsers.
 *
 *   fuzz list                              print every Bluetooth LE model
 *   fuzz run <family> <model> <seconds> <corpus>
 *   fuzz reduce <family> <corpora> <file>  write the fixture for a family
 *
 * "run" changes inputs at random and keeps each one that reaches code no
 * earlier input did. The sanitisers stop the program at the first memory error,
 * and the input responsible is written to <corpus>/CRASH.
 *
 * "reduce" keeps the fewest inputs that reach the same code, preferring those
 * that parse. Inputs that crash are left out. Its output is what
 * DriverFixtureTests reads: model, length and bytes, for each input.
 *
 * The calls are made in the order GenericParser makes them, because drivers
 * rely on the date being read first. See run.sh for how to build it.
 */
#include <dirent.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include <libdivecomputer/context.h>
#include <libdivecomputer/descriptor.h>
#include <libdivecomputer/parser.h>

#include "checksum.h"

#define LONGEST_INPUT 65536
#define MAX_INPUTS  60000
#define MAX_FIXTURE 4096    /* Longest input kept as a fixture */
#define MAX_POINTS  20000   /* Most readings from an input kept as a fixture */
#define TIME_LIMIT  60      /* Seconds before an input counts as a hang */

typedef struct {
    uint8_t *data;
    size_t size;
    unsigned int model;
    int rejected;
} input_t;

static input_t inputs[MAX_INPUTS];
static int ninputs;

/*--------------------------------------------------------------------
 * Coverage. The compiler calls these for every branch of the drivers.
 *------------------------------------------------------------------*/
static uint8_t *hits, *seen;
static size_t nbranches;

void __sanitizer_cov_trace_pc_guard_init(uint32_t *start, uint32_t *stop) {
    if (start == stop || *start) return;
    for (uint32_t *guard = start; guard < stop; guard++) *guard = (uint32_t)++nbranches;
    hits = calloc(nbranches + 1, 1);
    seen = calloc(nbranches + 1, 1);
}

void __sanitizer_cov_trace_pc_guard(uint32_t *guard) {
    if (hits && *guard && hits[*guard] < 255) hits[*guard]++;
}

/* How often a branch was taken, in steps, so that a loop running longer counts
 * as new but not every extra turn of it. */
static uint8_t step_of(uint8_t count) {
    return count < 3 ? count : count < 8 ? 4 : count < 32 ? 8 : count < 128 ? 16 : 32;
}

/* Records the coverage of the last input and returns whether any was new. */
static int is_new(int by_count) {
    int found = 0;
    for (size_t i = 1; i <= nbranches; i++) {
        uint8_t step = !hits[i] ? 0 : by_count ? step_of(hits[i]) : 1;
        if (step & ~seen[i]) {
            seen[i] |= step;
            found = 1;
        }
    }
    return found;
}

/*--------------------------------------------------------------------
 * Parsing one input
 *------------------------------------------------------------------*/
static dc_context_t *context;
static unsigned long nreadings;

static void count_reading(dc_sample_type_t type, const dc_sample_value_t *value, void *userdata) {
    (void)type; (void)value; (void)userdata;
    nreadings++;
}

static void ignore_message(dc_context_t *ctx, dc_loglevel_t level, const char *file, unsigned int line,
                           const char *function, const char *message, void *userdata) {
    (void)ctx; (void)level; (void)file; (void)line; (void)function; (void)message; (void)userdata;
}

/* Random changes never satisfy a checksum, so it is corrected first. */
static void correct_checksum(dc_family_t family, uint8_t *data, size_t size) {
    if (family != DC_FAMILY_DIVESOFT_FREEDOM || size < 64) return;
    unsigned int header = memcmp(data, "DivE", 4) == 0 ? 32 : 64;
    unsigned short crc = checksum_crc16r_ansi(data + 6, header - 6, 0xFFFF, 0x0000);
    data[4] = crc & 0xFF;
    data[5] = crc >> 8;
}

static int is_real_date(const dc_datetime_t *date) {
    static const int days[] = {31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31};
    int leap = (date->year % 4 == 0 && date->year % 100 != 0) || date->year % 400 == 0;
    return date->year >= 1970 && date->year <= 9999 && date->month >= 1 && date->month <= 12
        && date->day >= 1 && date->day <= days[date->month - 1] + (date->month == 2 && leap)
        && date->hour >= 0 && date->hour < 24 && date->minute >= 0 && date->minute < 60
        && date->second >= 0 && date->second < 60;
}

static void read_fields(dc_parser_t *parser) {
    static const dc_field_type_t single[] = {
        DC_FIELD_DIVETIME, DC_FIELD_MAXDEPTH, DC_FIELD_AVGDEPTH, DC_FIELD_SALINITY, DC_FIELD_ATMOSPHERIC,
        DC_FIELD_TEMPERATURE_SURFACE, DC_FIELD_TEMPERATURE_MINIMUM, DC_FIELD_TEMPERATURE_MAXIMUM,
        DC_FIELD_DIVEMODE, DC_FIELD_DECOMODEL, DC_FIELD_LOCATION
    };
    uint64_t value[16];
    for (size_t i = 0; i < sizeof(single) / sizeof(single[0]); i++) {
        dc_parser_get_field(parser, single[i], 0, value);
    }
    static const dc_field_type_t lists[][2] = {
        {DC_FIELD_GASMIX_COUNT, DC_FIELD_GASMIX}, {DC_FIELD_TANK_COUNT, DC_FIELD_TANK}
    };
    for (size_t i = 0; i < 2; i++) {
        unsigned int count = 0;
        if (dc_parser_get_field(parser, lists[i][0], 0, &count) != DC_STATUS_SUCCESS) continue;
        for (unsigned int j = 0; j < count; j++) dc_parser_get_field(parser, lists[i][1], j, value);
    }
}

/* Returns whether the input parsed as a whole dive. */
static int parse(dc_descriptor_t *descriptor, const uint8_t *data, size_t size) {
    /* The bridge refuses these before they reach a driver */
    dc_family_t family = dc_descriptor_get_type(descriptor);
    size_t minimum = family == DC_FAMILY_OCEANIC_ATOM2 || family == DC_FAMILY_PELAGIC_I330R ? 16 : 1;
    if (size < minimum) return 0;

    /* An exact copy, so that reading past the end is noticed */
    uint8_t *copy = malloc(size);
    memcpy(copy, data, size);

    int ok = 0;
    dc_parser_t *parser = NULL;
    if (dc_parser_new2(&parser, context, descriptor, copy, size) == DC_STATUS_SUCCESS) {
        dc_datetime_t date;
        if (dc_parser_get_datetime(parser, &date) == DC_STATUS_SUCCESS && is_real_date(&date)
            && dc_parser_samples_foreach(parser, count_reading, NULL) == DC_STATUS_SUCCESS) {
            read_fields(parser);
            ok = 1;
        }
        dc_parser_destroy(parser);
    }
    free(copy);
    return ok;
}

/*--------------------------------------------------------------------
 * Files
 *------------------------------------------------------------------*/
static void write_file(const char *directory, const char *name, const uint8_t *data, size_t size) {
    char path[1024];
    snprintf(path, sizeof(path), "%s/%s", directory, name);
    FILE *file = fopen(path, "wb");
    if (!file) return;
    fwrite(data, 1, size, file);
    fclose(file);
}

static void add_input(const uint8_t *data, size_t size, unsigned int model) {
    if (ninputs == MAX_INPUTS) return;
    input_t *input = &inputs[ninputs++];
    input->data = malloc(size + 1);
    memcpy(input->data, data, size);
    input->size = size;
    input->model = model;
}

static void load_corpus(const char *directory, unsigned int model) {
    static uint8_t buffer[LONGEST_INPUT];
    DIR *dir = opendir(directory);
    struct dirent *entry;
    while (dir && (entry = readdir(dir))) {
        if (entry->d_name[0] == '.' || strcmp(entry->d_name, "CRASH") == 0) continue;
        char path[2048];
        snprintf(path, sizeof(path), "%s/%s", directory, entry->d_name);
        FILE *file = fopen(path, "rb");
        if (!file) continue;
        add_input(buffer, fread(buffer, 1, sizeof(buffer), file), model);
        fclose(file);
    }
    if (dir) closedir(dir);
}

/*--------------------------------------------------------------------
 * Models
 *------------------------------------------------------------------*/

/* Calls back for each Bluetooth LE model, which keeps or frees the descriptor. */
static void for_each_model(void (*callback)(dc_descriptor_t *)) {
    dc_iterator_t *iterator = NULL;
    dc_descriptor_t *descriptor = NULL;
    dc_descriptor_iterator_new(&iterator, context);
    while (dc_iterator_next(iterator, &descriptor) == DC_STATUS_SUCCESS) {
        if (dc_descriptor_get_transports(descriptor) & DC_TRANSPORT_BLE) callback(descriptor);
        else dc_descriptor_free(descriptor);
    }
    dc_iterator_free(iterator);
}

static void print_model(dc_descriptor_t *descriptor) {
    printf("%u %u %s %s\n", dc_descriptor_get_type(descriptor), dc_descriptor_get_model(descriptor),
           dc_descriptor_get_vendor(descriptor), dc_descriptor_get_product(descriptor));
    dc_descriptor_free(descriptor);
}

static dc_descriptor_t *models[64];
static unsigned int nmodels, wanted_family;

static dc_descriptor_t *find_model(unsigned int model) {
    for (unsigned int i = 0; i < nmodels; i++) {
        if (dc_descriptor_get_model(models[i]) == model) return models[i];
    }
    return NULL;
}

static void keep_model(dc_descriptor_t *descriptor) {
    if (dc_descriptor_get_type(descriptor) != wanted_family || nmodels == 64
        || find_model(dc_descriptor_get_model(descriptor))) {
        dc_descriptor_free(descriptor);
    } else {
        models[nmodels++] = descriptor;
    }
}

/*--------------------------------------------------------------------
 * Fuzzing
 *------------------------------------------------------------------*/
static uint8_t current[LONGEST_INPUT];
static size_t current_size;
static const char *corpus_directory;

static void save_crash(void) {
    write_file(corpus_directory, "CRASH", current, current_size);
}

static void on_hang(int signal) {
    (void)signal;
    fprintf(stderr, "HANG: no result after %d seconds\n", TIME_LIMIT);
    save_crash();
    _exit(99);
}

static void on_abort(int signal) {
    (void)signal;
    save_crash();
}

static unsigned int random_number(unsigned int below) {
    static uint64_t state = 0;
    if (!state) state = (uint64_t)time(NULL) << 16 ^ (uint64_t)getpid() ^ 0x9E3779B97F4A7C15ull;
    state ^= state << 13;
    state ^= state >> 7;
    state ^= state << 17;
    return (unsigned int)(state >> 16) % below;
}

/* Opens a gap of `count` bytes at `position`. */
static int insert(size_t position, size_t count) {
    if (current_size + count > LONGEST_INPUT) return 0;
    memmove(current + position + count, current + position, current_size - position);
    current_size += count;
    return 1;
}

static void change_once(void) {
    static const uint8_t edges[] = {0x00, 0x01, 0x02, 0x7F, 0x80, 0xFE, 0xFF, 0x10, 0x20, 0x40};
    if (current_size == 0) {
        current_size = 1 + random_number(64);
        memset(current, 0, current_size);
    }
    /* A third of the changes go near the start, where headers are */
    size_t range = random_number(3) == 0 && current_size > 300 ? 300 : current_size;
    size_t position = random_number((unsigned int)range);
    size_t count = 1 + random_number(32);

    switch (random_number(10)) {
    case 0: current[position] ^= 1 << random_number(8); break;
    case 1: current[position] = random_number(256); break;
    case 2: current[position] = edges[random_number(sizeof(edges))]; break;
    case 3: current[position] += random_number(17) - 8; break;
    case 4: /* Insert random bytes or zeros */
        if (insert(position, count)) {
            for (size_t i = 0; i < count; i++) current[position + i] = random_number(2) ? random_number(256) : 0;
        }
        break;
    case 5: /* Remove */
        if (count < current_size - position) {
            memmove(current + position, current + position + count, current_size - position - count);
            current_size -= count;
        }
        break;
    case 6: /* Cut short */
        if (random_number(4) == 0) current_size = position;
        break;
    case 7: { /* Copy from another input */
        const input_t *other = &inputs[random_number(ninputs)];
        if (other->size == 0) break;
        size_t from = random_number((unsigned int)other->size);
        if (count > other->size - from) count = other->size - from;
        if (count > current_size - position) count = current_size - position;
        memcpy(current + position, other->data + from, count);
        break;
    }
    case 8: { /* Write a plausible length, in either byte order */
        size_t length = random_number(2) ? current_size : current_size - position;
        if (position + 2 > current_size) break;
        int swapped = random_number(2);
        current[position + swapped] = length & 0xFF;
        current[position + !swapped] = (length >> 8) & 0xFF;
        break;
    }
    case 9: /* Repeat what is there */
        if (position + count <= current_size) insert(position, count);
        break;
    }
}

static void add_starting_inputs(void) {
    static const size_t sizes[] = {1, 16, 36, 64, 128, 200, 256, 400, 512, 1024, 2048, 4096};
    for (size_t i = 0; i < sizeof(sizes) / sizeof(sizes[0]); i++) {
        for (int kind = 0; kind < 3; kind++) {
            for (size_t j = 0; j < sizes[i]; j++) {
                current[j] = kind == 0 || (kind == 1 && random_number(4)) ? 0 : random_number(256);
            }
            add_input(current, sizes[i], 0);
        }
    }
}

#if __has_feature(address_sanitizer)
void __sanitizer_set_death_callback(void (*callback)(void));
#endif

static int run(unsigned int model, int seconds) {
    dc_descriptor_t *descriptor = find_model(model);
    if (!descriptor) {
        fprintf(stderr, "No such Bluetooth LE model\n");
        return 2;
    }
    static int parsed[MAX_INPUTS];
    int nparsed = 0;
    unsigned long runs = 0;

    mkdir(corpus_directory, 0755);
    load_corpus(corpus_directory, model);
    if (ninputs == 0) add_starting_inputs();
    int nstarting = ninputs;

#if __has_feature(address_sanitizer)
    __sanitizer_set_death_callback(save_crash);
#endif
    signal(SIGALRM, on_hang);
    signal(SIGABRT, on_abort);

    time_t end = time(NULL) + seconds;
    for (int next = 0; next < nstarting || time(NULL) < end; next++) {
        const input_t *from = next < nstarting ? &inputs[next]
            : nparsed && random_number(2) ? &inputs[parsed[random_number(nparsed)]]
            : &inputs[random_number(ninputs)];
        current_size = from->size;
        memcpy(current, from->data, from->size);
        if (next >= nstarting) {
            for (int changes = 1 << random_number(5); changes > 0; changes--) change_once();
        }
        correct_checksum(wanted_family, current, current_size);

        memset(hits, 0, nbranches + 1);
        alarm(TIME_LIMIT);
        int ok = parse(descriptor, current, current_size);
        alarm(0);
        runs++;

        if (is_new(1) && ninputs < MAX_INPUTS) {
            if (ok) parsed[nparsed++] = ninputs;
            char name[32];
            snprintf(name, sizeof(name), "input%05d", ninputs);
            write_file(corpus_directory, name, current, current_size);
            add_input(current, current_size, model);
        }
    }
    printf("%u %u: %lu runs, %d inputs, %d of the new ones parse\n", wanted_family, model, runs, ninputs, nparsed);
    return 0;
}

/*--------------------------------------------------------------------
 * Reducing
 *------------------------------------------------------------------*/
static int shorter_first(const void *a, const void *b) {
    const input_t *x = a, *y = b;
    if (x->size != y->size) return x->size < y->size ? -1 : 1;
    int order = memcmp(x->data, y->data, x->size);
    return order ? order : (int)x->model - (int)y->model;
}

/* Tries the input in another process, so that a crash only rejects the input. */
static int is_safe(dc_descriptor_t *descriptor, const input_t *input) {
    fflush(NULL);
    pid_t child = fork();
    if (child == 0) {
        freopen("/dev/null", "w", stderr);
        alarm(5);
        nreadings = 0;
        parse(descriptor, input->data, input->size);
        _exit(nreadings > MAX_POINTS);
    }
    int status = 0;
    waitpid(child, &status, 0);
    return status == 0;
}

static void write_number(uint32_t value, FILE *file) {
    uint8_t bytes[] = {value & 0xFF, value >> 8 & 0xFF, value >> 16 & 0xFF, value >> 24};
    fwrite(bytes, 1, sizeof(bytes), file);
}

static int reduce(const char *corpora, const char *path) {
    for (unsigned int i = 0; i < nmodels; i++) {
        char directory[1024];
        snprintf(directory, sizeof(directory), "%s/%u_%u", corpora, wanted_family, dc_descriptor_get_model(models[i]));
        load_corpus(directory, dc_descriptor_get_model(models[i]));
    }
    qsort(inputs, ninputs, sizeof(inputs[0]), shorter_first);

    FILE *file = fopen(path, "wb");
    if (!file) return 1;
    int kept = 0, rejected = 0;
    /* First the inputs that parse, then what is needed to reach the rest */
    for (int pass = 0; pass < 2; pass++) {
        for (int i = 0; i < ninputs; i++) {
            input_t *input = &inputs[i];
            dc_descriptor_t *descriptor = find_model(input->model);
            if (pass == 0) {
                correct_checksum(wanted_family, input->data, input->size);
                input->rejected = input->size > MAX_FIXTURE || !is_safe(descriptor, input);
                rejected += input->rejected;
            }
            if (input->rejected) continue;

            memset(hits, 0, nbranches + 1);
            if (!parse(descriptor, input->data, input->size) && pass == 0) continue;
            if (!is_new(0)) continue;
            write_number(input->model, file);
            write_number((uint32_t)input->size, file);
            fwrite(input->data, 1, input->size, file);
            kept++;
        }
    }
    fclose(file);
    printf("%u: kept %d of %d inputs, rejected %d\n", wanted_family, kept, ninputs, rejected);
    return 0;
}

int main(int argc, char **argv) {
    dc_context_new(&context);
    /* Building the messages reads the data too, so it is checked as well */
    dc_context_set_loglevel(context, DC_LOGLEVEL_ALL);
    dc_context_set_logfunc(context, ignore_message, NULL);

    if (argc == 2 && strcmp(argv[1], "list") == 0) {
        for_each_model(print_model);
        return 0;
    }
    if (argc > 2) {
        wanted_family = (unsigned int)strtoul(argv[2], NULL, 0);
        for_each_model(keep_model);
    }
    if (argc == 6 && strcmp(argv[1], "run") == 0) {
        corpus_directory = argv[5];
        return run((unsigned int)strtoul(argv[3], NULL, 0), atoi(argv[4]));
    }
    if (argc == 5 && strcmp(argv[1], "reduce") == 0) {
        return reduce(argv[3], argv[4]);
    }
    fprintf(stderr, "usage: fuzz list | run <family> <model> <seconds> <corpus> | reduce <family> <corpora> <file>\n");
    return 2;
}
