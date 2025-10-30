#!/bin/bash

# This script waits for a process specified by a command-line argument to complete.

# --- Usage and Argument Validation ---
# Check if the process name argument is provided.
if [ -z "$1" ]; then
    echo "Error: You must provide a process name to wait for."
    echo "Usage: $0 <process_name>"
    echo "Example: $0 build_clean"
    exit 1
fi

# The name of the process to wait for.
PROCESS_NAME="$1"

# --- Main Logic ---
echo -n "Waiting for process '$PROCESS_NAME'"

# Use a loop to repeatedly check for the process.
# `pgrep -f` searches for processes by their full command line.
# We then pipe the list of PIDs to `grep -v "$$"` to exclude the current script's PID.
# The `-q` (quiet) option for grep prevents any output.
while pgrep -f "$PROCESS_NAME" | grep -v -q "$$"; do
    echo -n "."
    sleep 1
done

echo ". Done"

exit 0
