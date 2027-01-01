#include <stdlib.h>
#include <zlib.h>
#include <stdint.h>
#include <stddef.h>
#include <limits.h>

int lab_inflate(const uint8_t *input, size_t input_size,
                uint8_t *output, size_t output_size) {
    if (input_size > UINT_MAX || output_size > UINT_MAX) return -1;
    z_stream stream = {0};
    stream.next_in = (Bytef *)input;
    stream.avail_in = (uInt)input_size;
    stream.next_out = output;
    stream.avail_out = (uInt)output_size;
    if (inflateInit2(&stream, -MAX_WBITS) != Z_OK) return -2;
    int result = inflate(&stream, Z_FINISH);
    int valid = result == Z_STREAM_END && stream.total_out == output_size
                && stream.total_in == input_size;
    inflateEnd(&stream);
    return valid ? 0 : -3;
}

uint32_t lab_crc32(const uint8_t *bytes, size_t count) {
    uLong crc = crc32(0L, Z_NULL, 0);
    while (count) {
        uInt chunk = count > UINT_MAX ? UINT_MAX : (uInt)count;
        crc = crc32(crc, bytes, chunk);
        bytes += chunk;
        count -= chunk;
    }
    return (uint32_t)crc;
}

long lab_inflate_zlib(const uint8_t *input, size_t input_size,
                      uint8_t *output, size_t capacity) {
    uLongf length = capacity;
    int result = uncompress(output, &length, input, input_size);
    return result == Z_OK ? (long)length : -1;
}

// Some PdgCntEditor directories end at the last DEFLATE block. Accept this
// layout only with a valid zlib header and no bytes after the complete block.
long lab_inflate_contents_without_adler(const uint8_t *input, size_t input_size,
                                        uint8_t *output, size_t capacity) {
    if (input_size <= 2 || input_size > UINT_MAX || capacity > UINT_MAX) return -1;
    unsigned cmf = input[0], flg = input[1];
    unsigned window = cmf >> 4;
    if ((cmf & 0x0f) != Z_DEFLATED || window > 7 || ((cmf << 8) | flg) % 31 != 0
        || (flg & 0x20) != 0) return -1;

    z_stream stream = {0};
    stream.next_in = (Bytef *)input + 2;
    stream.avail_in = (uInt)(input_size - 2);
    stream.next_out = output;
    stream.avail_out = (uInt)capacity;
    if (inflateInit2(&stream, -((int)window + 8)) != Z_OK) return -1;
    int result = inflate(&stream, Z_FINISH);
    long length = result == Z_STREAM_END && stream.avail_in == 0 ? (long)stream.total_out : -1;
    inflateEnd(&stream);
    return length;
}

long lab_inflate_prefix(const uint8_t *input, size_t input_size,
                        uint8_t *output, size_t capacity) {
    if (input_size > UINT_MAX || capacity > UINT_MAX) return -1;
    z_stream stream = {0};
    stream.next_in = (Bytef *)input; stream.avail_in = (uInt)input_size;
    stream.next_out = output; stream.avail_out = (uInt)capacity;
    if (inflateInit2(&stream, -MAX_WBITS) != Z_OK) return -1;
    int result = inflate(&stream, Z_NO_FLUSH);
    long count = (result == Z_OK || result == Z_STREAM_END) ? (long)stream.total_out : -1;
    inflateEnd(&stream);
    return count;
}

long lab_deflate_bound(size_t count) { return (long)compressBound(count); }
long lab_deflate_zlib(const uint8_t *input, size_t count, uint8_t *output, size_t capacity) {
    uLongf size = capacity;
    return compress2(output, &size, input, count, Z_DEFAULT_COMPRESSION) == Z_OK ? (long)size : -1;
}

// Lossless alternative for binary rows and 8-bit samples. Include a PNG
// row tag so PDF readers can invert every row without external state.
long lab_deflate_rows(const uint8_t *input, size_t row, size_t height,
                      uint8_t *output, size_t capacity) {
    if (!row || !height || row >= SIZE_MAX / height) return -1;
    size_t n=(row+1)*height;
    uint8_t *data=malloc(n);
    if (!data) return -1;
    for (size_t y=0;y<height;++y) {
        const uint8_t *p=input+y*row;
        uint8_t *dst=data+y*(row+1);
        dst[0]=2;
        for (size_t x=0;x<row;++x) dst[1+x]=p[x]-(y?(p-row)[x]:0);
    }
    uLongf size=capacity;
    int result=compress2(output,&size,data,n,Z_BEST_COMPRESSION);
    free(data);
    return result==Z_OK ? (long)size : -1;
}

// Try a second reversible PNG filter sequence. Row tags are part of the stream.
// The input is the exact same samples as for the original Flate candidate.
long lab_deflate_adaptive(const uint8_t *src, size_t row, size_t height, size_t bpp,
                          uint8_t *output, size_t capacity) {
    if (!row || !height || !bpp || bpp > row || row >= SIZE_MAX/height) return -1;
    size_t n=(row+1)*height;
    uint8_t *data=malloc(n);
    if (!data) return -1;
    for (size_t y=0;y<height;y++) {
        const uint8_t *p=src+y*row;
        const uint8_t *up=y ? p-row : NULL;
        uint8_t *dst=data+y*(row+1);
        uint64_t costs[3]={0};
        for (size_t x=0;x<row;x++) {
            int a=x<bpp ? 0 : p[x-bpp], b=up ? up[x] : 0;
            costs[0]+=abs((int8_t)p[x]);
            costs[1]+=abs((int8_t)(p[x]-a));
            costs[2]+=abs((int8_t)(p[x]-b));
        }
        int mode=costs[0]<=costs[1] ? 0:1;
        if (costs[2]<costs[mode]) mode=2;
        dst[0]=(uint8_t)mode;
        for (size_t x=0;x<row;x++) {
            unsigned prediction=mode==2 && up ? up[x] : mode==1 && x>=bpp ? p[x-bpp] : 0;
            dst[x+1]=(uint8_t)(p[x]-prediction);
        }
    }
    uLongf size=capacity;
    int result=compress2(output,&size,data,n,Z_DEFAULT_COMPRESSION);
    free(data);
    return result==Z_OK ? (long)size : -1;
}

// Keep the standard stream if the extra trials cannot beat its size.
// For multi-bit scans Paeth predicts across strokes in both directions.
long lab_deflate_dense(const uint8_t *src, size_t row, size_t height, size_t bpp,
                       uint8_t *dst, size_t capacity) {
    if (!src || !dst || !row || !height || row>=SIZE_MAX/height || bpp>row) return -1;
    uLongf out=capacity;
    if (!bpp) {
        return compress2(dst,&out,src,row*height,Z_BEST_COMPRESSION)==Z_OK ? (long)out : -1;
    }
    size_t length=(row+1)*height;
    uint8_t *buffer=malloc(length);
    if (!buffer) return -1;
    for (size_t y=0;y<height;y++) {
        const uint8_t *r=src+y*row,*up=y ? r-row:NULL;
        uint8_t *encoded=buffer+y*(row+1);
        encoded[0]=4;
        for (size_t x=0;x<row;x++) {
            int a=x>=bpp ? r[x-bpp]:0, b=up ? up[x]:0, c=up && x>=bpp ? up[x-bpp]:0;
            int pa=abs(b-c),pb=abs(a-c),pc=abs(a+b-2*c);
            int prediction=pa<=pb && pa<=pc ? a : pb<=pc ? b : c;
            encoded[x+1]=(uint8_t)(r[x]-prediction);
        }
    }
    int status=compress2(dst,&out,buffer,length,Z_DEFAULT_COMPRESSION);
    free(buffer);
    return status==Z_OK ? (long)out : -1;
}
