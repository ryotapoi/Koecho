#!/bin/sh

echo "=== Input (stdin) ==="
cat
printf '\n\n'
echo "=== Environment ==="
echo "KOECHO_SELECTION: ${KOECHO_SELECTION:-(empty)}"
echo "KOECHO_SELECTION_START: ${KOECHO_SELECTION_START:-(empty)}"
echo "KOECHO_SELECTION_END: ${KOECHO_SELECTION_END:-(empty)}"
echo "KOECHO_PROMPT: ${KOECHO_PROMPT:-(empty)}"
