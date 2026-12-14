# Build with the AVX-512 SBCL fork when it is there, else plain sbcl.
LISP ?= $(if $(wildcard $(HOME)/repos/sbcl-512/run-sbcl.sh),$(HOME)/repos/sbcl-512/run-sbcl.sh,sbcl)

LISPFLAGS := --noinform --no-userinit --non-interactive

PROGRAM := bin/grep

.PHONY: all test clean

all: $(PROGRAM)

$(PROGRAM): grep.asd $(wildcard src/*.cl ../consutils/common/*.asd ../consutils/common/src/*.cl ../cons-rg/*.asd ../cons-rg/src/*.cl)
	@mkdir -p bin
	rm -f $(PROGRAM)
	$(LISP) $(LISPFLAGS) \
		--eval '(require :asdf)' \
		--eval '(push (uiop:getcwd) asdf:*central-registry*)' \
		--eval '(asdf:make "grep")'

test: $(PROGRAM)
	$(LISP) --script tests/test-api.lisp
	sh tests/test-gnu.sh $(PROGRAM)
	GREP_DFA=scan sh tests/test-gnu.sh $(PROGRAM)

clean:
	rm -f src/*.fasl $(PROGRAM)
