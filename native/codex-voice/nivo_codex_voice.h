#ifndef NIVO_CODEX_VOICE_H
#define NIVO_CODEX_VOICE_H

#include <stdbool.h>

typedef void (*NivoCodexEvent)(const char *message);

bool nivo_codex_start(const char *home, NivoCodexEvent event);
bool nivo_codex_send(const char *message);

#endif
