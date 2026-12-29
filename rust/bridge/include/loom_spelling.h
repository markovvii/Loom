#ifndef LOOM_SPELLING_H
#define LOOM_SPELLING_H

#include "loom_bridge.h"

typedef struct { size_t start; size_t end; bool ok; } LoomSpellingRange;

uint8_t loom_spelling_script(const char *_Nonnull text, size_t length, bool tag);
LoomBridgeAnswer loom_spelling_words(const uint16_t *_Nonnull text, size_t length);
LoomBridgeAnswer loom_spelling_scan(const uint16_t *_Nonnull text, size_t length, size_t start, size_t end);
LoomSpellingRange loom_spelling_surroundings(const uint16_t *_Nonnull text, size_t length, size_t start, size_t end);
LoomBridgeAnswer loom_spelling_finished(const uint16_t *_Nonnull text, size_t length);
LoomBridgeAnswer loom_spelling_open(const uint8_t *_Nonnull affixes, size_t affixes_length, const uint8_t *_Nonnull words, size_t words_length);
uint32_t loom_dictionary_flags(uint64_t dictionary, const uint8_t *_Nonnull input, size_t count, uint8_t *_Nonnull output, size_t length);
bool loom_spelling_accepts_one(uint64_t dictionary, const char *_Nonnull word, size_t length);
uint32_t loom_spelling_accepts(const uint64_t *_Nonnull dictionaries, size_t dictionary_count, const uint16_t *_Nonnull words, size_t words_length, uint8_t *_Nonnull output, size_t output_length);
LoomBridgeAnswer loom_spelling_misspellings(const uint64_t *_Nonnull dictionaries, const uint8_t *_Nonnull scripts, size_t dictionary_count, const uint16_t *_Nonnull text, size_t text_length);
LoomBridgeAnswer loom_spelling_suggestions(uint64_t dictionary, const uint16_t *_Nonnull word, size_t length, size_t limit);
bool loom_spelling_may_change(const uint16_t *_Nonnull word, size_t length, bool starts_sentence);
LoomBridgeAnswer loom_spelling_choice(const uint16_t *_Nonnull word, size_t word_length, const uint16_t *_Nonnull candidates, size_t candidates_length);

#endif
