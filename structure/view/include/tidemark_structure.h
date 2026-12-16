#ifndef TIDEMARK_STRUCTURE_H
#define TIDEMARK_STRUCTURE_H

// Input is a borrowed NUL-terminated UTF-8 JSON string. Output is owned by Rust.
// All calls return JSON, including {"error": "..."} on a top-level failure.
char *tidemark_structure_compute(const char *input);
char *tidemark_bars_prepare(const char *input);
char *tidemark_structure_live(const char *input);
char *tidemark_bars_minute_tail(const char *input);
char *tidemark_bars_daily_connects(const char *input);
char *tidemark_bars_three_day_low(const char *input);
void tidemark_structure_free(char *output);

#endif
