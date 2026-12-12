/*
 * mkhash: read a password on stdin (first line) and print its MD5-crypt hash with a random
 * salt, for uhttpd's /etc/httpd.conf. `uhttpd -m` exists but always uses an empty salt.
 * The password never appears in argv.
 */
#define _GNU_SOURCE
#include <crypt.h>
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(void) {
	static const char abc[] = "./0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
	char pw[128], salt[16] = "$1$", rnd[8];
	if (!fgets(pw, sizeof pw, stdin)) return 1;
	pw[strcspn(pw, "\r\n")] = 0;
	int fd = open("/dev/urandom", O_RDONLY);
	if (fd < 0 || read(fd, rnd, sizeof rnd) != (ssize_t)sizeof rnd) return 1;
	close(fd);
	for (int i = 0; i < 8; i++) salt[3 + i] = abc[(unsigned char)rnd[i] % 64];
	salt[11] = '$';
	salt[12] = 0;
	const char *h = crypt(pw, salt);
	if (!h || strncmp(h, "$1$", 3) != 0) return 1;
	puts(h);
	return 0;
}
