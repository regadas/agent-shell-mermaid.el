EMACS ?= emacs
LOAD_PATH ?= -L .

.PHONY: compile test clean

compile:
	$(EMACS) -Q --batch $(LOAD_PATH) --eval '(setq byte-compile-error-on-warn t)' -f batch-byte-compile agent-shell-mermaid.el

test:
	$(EMACS) -Q --batch $(LOAD_PATH) -l ert -l agent-shell-mermaid-test.el -f ert-run-tests-batch-and-exit

clean:
	rm -f *.elc
