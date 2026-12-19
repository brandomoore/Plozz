// Keep Python startup and filesystem polling out of warm TV commands.
#include <err.h>
#include <libgen.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc < 2) errx(2, "Expected a probe command");
    if (chdir(dirname(argv[0]))) err(1, "session directory");
    alarm(35);
    struct sockaddr_un addr = {.sun_family = AF_UNIX, .sun_path = "control.sock"};
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0 || connect(fd, (struct sockaddr *)&addr, sizeof(addr))) err(1, "probe connection");
    FILE *input = fdopen(fd, "r");
    if (!input) err(1, "probe stream");
    for (int i = 1; i < argc; i++) {
        alarm(35);
        size_t n = strlen(argv[i]);
        if (!n || n > 4096 || strpbrk(argv[i], "\n\r")) errx(2, "Invalid probe command");
        if (dprintf(fd, "%s\n", argv[i]) != (int)n + 1) errx(1, "Incomplete request; do not replay the command");
        char *line = NULL;
        size_t capacity = 0;
        ssize_t length = getline(&line, &capacity, input);
        if (length < 2 || line[length - 1] != '\n') errx(1, "Incomplete reply; do not replay the command");
        fputs(line + 1, stdout);
        if (line[0] != '+') return 1;
        free(line);
    }
    fclose(input);
    return 0;
}
