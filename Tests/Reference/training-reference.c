/* dump_data.c seeds rand() with the process ID. Fix that input in the
   reference executable so its training augmentation can be replayed. */
#include <stdlib.h>
#include <unistd.h>

static pid_t training_seed(void) {
    const char *seed = getenv("OPUS_TRAINING_SEED");
    return seed ? (pid_t)strtoul(seed,NULL,10) : getpid();
}
#define getpid training_seed
#include "dnn/dump_data.c"
