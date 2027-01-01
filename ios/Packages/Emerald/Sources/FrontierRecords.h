#pragma once
#include <stdbool.h>
#include <stdint.h>

typedef struct {
  char name[32];
  uint16_t score;
} FrontierRank;

typedef struct {
  char level[16], status[12];
  uint16_t current, best, total, swaps, bestSwaps;
} FrontierResult;

typedef struct {
  char facility[48], format[24], level[32], metric[32];
  FrontierRank ranks[3];
  uint8_t category;
  bool openLevel, ready;
  // Only lobby results show both levels at once. The Ranking Hall instead
  // supplies three names and scores for one level, then turns the page.
  bool lobby;
  char record[32], total[32], extra[48];
  FrontierResult levels[2];
} FrontierRecordsState;

bool frontierRecordsRead(FrontierRecordsState *out);
