// A stand-in coding agent for the end-to-end tests. Compiled under two names
// (cm-e2e-busy, cm-e2e-idle) that the test config registers as agents.
//
//   fake-agent busy [seconds]   burn one core, like an agent running a tool
//   fake-agent idle [seconds]   sleep, like an open session waiting for input
//
// Exits on its own after `seconds` (default 300) so a failed test can't leave
// a CPU-burning process behind.
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

int main(int argc, char **argv) {
    const char *mode = argc > 1 ? argv[1] : "idle";
    int seconds = argc > 2 ? atoi(argv[2]) : 300;
    alarm(seconds > 0 ? (unsigned)seconds : 300);  // SIGALRM ends the process
    if (strcmp(mode, "busy") == 0) {
        volatile unsigned long x = 0;
        for (;;) x++;
    }
    for (;;) pause();
}
