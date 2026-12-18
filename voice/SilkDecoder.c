#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include "SKP_Silk_SDK_API.h"

// wechat-cli wraps the decoder's raw 24 kHz mono PCM in a WAV header.
static int decode(FILE *input, FILE *output, void *state) {
    int first = fgetc(input);
    if (first != 0x02) {  // WeChat prefixes the standard SILK header.
        ungetc(first, input);
    }
    char header[9];
    if (fread(header, 1, sizeof header, input) != sizeof header ||
        memcmp(header, "#!SILK_V3", sizeof header) != 0) {
        return 1;
    }

    SKP_SILK_SDK_DecControlStruct control = {.API_sampleRate = 24000, .framesPerPacket = 1};
    unsigned char packet[1024];  // SDK maximum compressed packet size
    short samples[480];          // 20 ms per decoded frame
    int low;
    while ((low = fgetc(input)) != EOF) {
        int high = fgetc(input);
        if (high == EOF) {
            return 1;
        }
        size_t length = low | (high << 8);
        if (length == 0xffff) {
            break;
        }
        if (length < 4 || length > sizeof packet || fread(packet, 1, length, input) != length) {
            return 1;
        }
        do {
            short count = 480;
            if (SKP_Silk_SDK_Decode(state, &control, 0, packet, (int)length, samples, &count) ||
                count != 480 || fwrite(samples, sizeof(short), count, output) != (size_t)count) {
                return 1;
            }
        } while (control.moreInternalDecoderFrames);
    }
    return ferror(input) || ftell(output) <= 0;
}

int main(int argc, char **argv) {
    int size;
    if (argc != 3 || SKP_Silk_SDK_Get_Decoder_Size(&size)) {
        return 1;
    }
    void *state = malloc(size);
    if (!state || SKP_Silk_SDK_InitDecoder(state)) {
        return 1;
    }
    umask(0077);
    FILE *input = fopen(argv[1], "rb");
    FILE *output = input ? fopen(argv[2], "wb") : NULL;
    if (!output) {
        perror("Cannot open SILK input or PCM output");
        return 1;
    }
    int failed = decode(input, output, state);
    free(state);
    fclose(input);
    if (fclose(output) || failed) {
        remove(argv[2]);
        fprintf(stderr, "Failed to decode SILK audio\n");
        return 1;
    }
    return 0;
}
