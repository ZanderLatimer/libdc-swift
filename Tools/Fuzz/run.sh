#!/bin/bash
# Builds the fuzzer and runs it on every Bluetooth LE model.
#
#   run.sh [seconds per model] [working directory]
#
# The inputs found are kept in the working directory and used as the starting
# point next time. To make a fixture from them afterwards, use "fuzz reduce".
set -eu

seconds=${1:-30}
work=${2:-$HOME/Library/Caches/libdc-swift-fuzz}
repository=$(cd "$(dirname "$0")/../.." && pwd)
library=$repository/libdivecomputer
mkdir -p "$work/objects" "$work/corpus" "$work/logs"
rm -f "$work"/logs/*

# The same files as Package.swift, with the same definitions. Signed overflow,
# shifts and pointer arithmetic are left out: upstream relies on them, and they
# give the expected result on every processor this package runs on.
sources=$(ls "$library"/src/*.c | grep -vE '/(bluetooth|irda|serial_posix|socket|usb|usbhid)\.c$')
flags="-g -O1 -I$library/include -I$library/include/libdivecomputer -I$library/src"
checks="-fsanitize=address,undefined -fno-sanitize-recover=undefined"
checks="$checks -fno-sanitize=float-divide-by-zero,integer-divide-by-zero,pointer-overflow,shift,signed-integer-overflow"
(cd "$work/objects" && xcrun clang $flags $checks -w -DHAVE_PTHREAD_H -DENABLE_LOGGING \
    -fsanitize-coverage=trace-pc-guard -c $sources)
xcrun clang $flags $checks -Wall -Wextra "$repository/Tools/Fuzz/fuzz.c" "$work"/objects/*.o -o "$work/fuzz"

export work seconds
export ASAN_OPTIONS=allocator_may_return_null=1 UBSAN_OPTIONS=print_stacktrace=1
"$work/fuzz" list | awk '{print $1, $2}' | sort -u | xargs -P "$(sysctl -n hw.ncpu)" -L 1 bash -c '
    "$work/fuzz" run $0 $1 "$seconds" "$work/corpus/$0_$1" > "$work/logs/$0_$1.txt" 2>&1 || echo "$0 $1" >> "$work/logs/failed"
' 2> /dev/null

if [ -f "$work/logs/failed" ]; then
    echo "Failed (family and model):"
    sort "$work/logs/failed"
    grep -hE "runtime error|^SUMMARY|HANG" "$work"/logs/*.txt | sort | uniq -c | sort -rn
    exit 1
fi
echo "No failures"
