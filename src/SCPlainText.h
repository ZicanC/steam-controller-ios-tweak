// SCPlainText — blanks, letters, digits and numbers as they are in C.
//
// isspace(), strcasecmp(), strtod() and their like go by the language the program has chosen
// with setlocale(). The tweak lives in games, and a game may choose one: then a number may need
// a decimal comma, and the last byte of "加" is a blank. What a settings file means must not
// depend on that.

#ifndef SCPLAINTEXT_H
#define SCPLAINTEXT_H

#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <xlocale.h>

static inline bool SCIsBlank(char c) { return c == ' ' || (c >= '\t' && c <= '\r'); }
static inline bool SCIsDigit(char c) { return c >= '0' && c <= '9'; }
static inline bool SCIsCapital(char c) { return c >= 'A' && c <= 'Z'; }
static inline bool SCIsSmall(char c) { return c >= 'a' && c <= 'z'; }
static inline char SCToSmall(char c) { return SCIsCapital(c) ? (char)(c + 'a' - 'A') : c; }
static inline char SCToCapital(char c) { return SCIsSmall(c) ? (char)(c + 'A' - 'a') : c; }
static inline bool SCIsHexDigit(char c) { return SCIsDigit(c) || (SCToSmall(c) >= 'a' && SCToSmall(c) <= 'f'); }

// NULL is C's own locale. Capitals and small letters are the same in all of these.
static inline int SCCompare(const char *a, const char *b) { return strcasecmp_l(a, b, NULL); }
static inline bool SCSame(const char *a, const char *b) { return strcasecmp_l(a, b, NULL) == 0; }
static inline bool SCBegins(const char *text, const char *with) { return strncasecmp_l(text, with, strlen(with), NULL) == 0; }
static inline const char *SCFind(const char *text, const char *what) { return strcasestr_l(text, what, NULL); }

static inline double SCNumber(const char *text, char **end) { return strtod_l(text, end, NULL); }

#endif
