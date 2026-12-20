// Keep Python startup and filesystem polling out of warm fixture commands.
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
    const int stream = argc == 2 && strcmp(argv[1], "--stream") == 0;
    char request[4098];
    for (int i = 1; stream || i < argc; i++) {
        const char *command;
        if (stream) {
            alarm(120);
            if (!fgets(request, sizeof(request), stdin)) {
                if (ferror(stdin)) err(1, "probe input");
                break;
            }
            if (!strchr(request, '\n')) errx(2, "Incomplete probe command");
            request[strcspn(request, "\n")] = 0;
            command = request;
        } else {
            command = argv[i];
        }
        alarm(35);
        size_t n = strlen(command);
        if (!n || n > 4096 || strpbrk(command, "\n\r")) errx(2, "Invalid probe command");
        if (dprintf(fd, "%s\n", command) != (int)n + 1) errx(1, "Incomplete request; do not replay the command");
        char *line = NULL;
        size_t capacity = 0;
        ssize_t length = getline(&line, &capacity, input);
        if (length < 2 || line[length - 1] != '\n') errx(1, "Incomplete reply; do not replay the command");
        fputs(line + 1, stdout);
        fflush(stdout);
        if (line[0] != '+') return 1;
        free(line);
        if (!strcmp(command, "quit")) break;
    }
    fclose(input);
    return 0;
}
