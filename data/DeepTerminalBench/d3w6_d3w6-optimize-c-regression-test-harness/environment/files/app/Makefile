CC = gcc
CFLAGS = -Wall -Wextra -std=c11
LDFLAGS = -lm
INCLUDES = -I/app/include
SRCDIR = /app/src
BUILDDIR = /app/build

SOURCES = $(SRCDIR)/test_harness.c $(SRCDIR)/test_runner.c $(SRCDIR)/test_alloc.c
OBJECTS = $(BUILDDIR)/test_harness.o $(BUILDDIR)/test_runner.o $(BUILDDIR)/test_alloc.o
TARGET = $(BUILDDIR)/test_harness

.PHONY: all clean

all: $(TARGET)

$(TARGET): $(OBJECTS)
	$(CC) $(CFLAGS) -o $@ $^ $(LDFLAGS)

$(BUILDDIR)/test_harness.o: $(SRCDIR)/test_harness.c
	@mkdir -p $(BUILDDIR)
	$(CC) $(CFLAGS) $(INCLUDES) -c -o $@ $<

$(BUILDDIR)/test_runner.o: $(SRCDIR)/test_runner.c
	@mkdir -p $(BUILDDIR)
	$(CC) $(CFLAGS) $(INCLUDES) -c -o $@ $<

$(BUILDDIR)/test_alloc.o: $(SRCDIR)/test_alloc.c
	@mkdir -p $(BUILDDIR)
	$(CC) $(CFLAGS) $(INCLUDES) -c -o $@ $<

clean:
	rm -rf $(BUILDDIR)
