#pragma once
#include <stddef.h>
typedef struct TempoState TempoState;
TempoState *tempo_create(int rate,int channels);
void tempo_feed(TempoState *state,const double *samples,size_t count);
double tempo_result(TempoState *state);
void tempo_free(TempoState *state);
