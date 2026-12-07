eio.so: eio_preload.c
	$(CC) -shared -fPIC -O2 -o $@ $< -ldl
clean:
	rm -f eio.so
.PHONY: clean
