#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv)
{
	FILE *f = fopen(argv[1], "r");
	char *line = NULL;
	char buf[256];
	size_t n = 0, got, total = 0;
	int c = 0;

	if (!f)
		return 2;
	while (getline(&line, &n, f) != -1)
		if (line[0] != '#')
			c++;
	printf("getline: %d lines, eof=%d, error=%d\n", c, feof(f), ferror(f));
	free(line);
	rewind(f);
	c = 0;
	while (fgets(buf, sizeof(buf), f))
		if (buf[0] != '#')
			c++;
	printf("fgets: %d lines, eof=%d, error=%d\n", c, feof(f), ferror(f));
	rewind(f);
	while ((got = fread(buf, 1, sizeof(buf), f)) > 0)
		total += got;
	printf("fread: %zu bytes, eof=%d, error=%d\n", total, feof(f), ferror(f));
	return 0;
}
