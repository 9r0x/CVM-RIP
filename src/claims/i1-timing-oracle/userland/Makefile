
CFLAGS   ?= -O2 -Wall -Wextra
CPPFLAGS += -Iinclude
PYTHON   ?= python3

LIBDIR   = libnpfsm
LIB_A    = $(LIBDIR)/libnpfsm.a
LIB_SO   = $(LIBDIR)/libnpfsm.so
LIB_OBJ  = $(LIBDIR)/libnpfsm.o
PROBE    = pmc_probe

.PHONY: all everything lib probe check clean

all: everything
everything: lib probe check

lib: $(LIB_A) $(LIB_SO)
probe: $(PROBE)

$(PROBE): $(PROBE).c $(LIB_A) include/npfsm.h ../modules/uapi/npfsm.h
	$(CC) $(CFLAGS) $(CPPFLAGS) -o $@ $< $(LIB_A)

$(LIB_OBJ): $(LIBDIR)/libnpfsm.c include/npfsm.h ../modules/uapi/npfsm.h
	$(CC) $(CFLAGS) $(CPPFLAGS) -fPIC -c -o $@ $<

$(LIB_A): $(LIB_OBJ)
	$(AR) rcs $@ $^

$(LIB_SO): $(LIB_OBJ)
	$(CC) $(CFLAGS) $(LDFLAGS) -shared -o $@ $^

check:
	$(PYTHON) -m py_compile lab.py nbd_server.py

clean:
	rm -f $(LIB_OBJ) $(LIB_A) $(LIB_SO) $(PROBE)
	rm -rf __pycache__
