#!/bin/sh
# Builds and runs the unit tests (no Bluetooth or audio hardware needed).
set -e
cd "$(dirname "$0")"
OUT="${TMPDIR:-/tmp}/bab-tests"
mkdir -p "$OUT"
SAN="-g -fsanitize=address,undefined -fno-sanitize-recover=undefined"
cc -Wall $SAN -I../src -o "$OUT/test_avdtp_frame" test_avdtp_frame.c
cc -Wall $SAN -I../src -o "$OUT/test_latm" test_latm.c ../src/latm.c
clang -fobjc-arc -Wall $SAN -DBAB_TESTS -I../src -o "$OUT/test_player" test_player.m ../src/AACPlayer.m \
  -framework Foundation -framework AudioToolbox -framework CoreAudio
# The SBC decoder is third-party code and built as in the app, without the sanitizers.
(cd "$OUT" && clang -O2 -w -c "$OLDPWD"/../third_party/sbc/srce/*.c -I"$OLDPWD/../third_party/sbc/include")
clang -fobjc-arc -Wall $SAN -I../src -I../third_party/sbc/include -o "$OUT/test_protocol" test_protocol.m \
  ../src/SinkSession.m ../src/AVRCP.m ../src/PacedWriter.m ../src/AACPlayer.m ../src/LinkPriority.m ../src/latm.c "$OUT"/*.o \
  -framework Foundation -framework IOBluetooth -framework CoreBluetooth -framework AudioToolbox -framework CoreAudio
for t in test_avdtp_frame test_latm test_player test_protocol; do "$OUT/$t"; done
