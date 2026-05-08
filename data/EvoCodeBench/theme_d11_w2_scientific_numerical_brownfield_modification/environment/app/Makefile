CC      = gcc
CFLAGS  = -Wall -Wextra -O2 -Iinclude
LDFLAGS = -lm

SRC     = src/main.c src/dense.c src/vector.c src/io.c
OBJ     = $(SRC:.c=.o)
BIN     = numsim

.PHONY: all clean

all: $(BIN)

$(BIN): $(SRC)
	$(CC) $(CFLAGS) -o $@ $^ $(LDFLAGS)

clean:
	rm -f $(BIN) $(OBJ)
