#ifndef TIDEMARK_STRUCTURE_H
#define TIDEMARK_STRUCTURE_H

// Input is a borrowed NUL-terminated UTF-8 JSON string. Output is owned by Rust.
// Both calls return JSON, including {"error": "..."} on a top-level failure.
char *tidemark_structure_compute(const char *input);
char *tidemark_bars_prepare(const char *input);
void tidemark_structure_free(char *output);

#endif
