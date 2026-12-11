#!/bin/bash
e=$'\033'; b=$'\a'
echo "SGR-SAMPLE-BEGIN"
echo "attr: ${e}[1mbold${e}[22m ${e}[2mdim${e}[22m ${e}[3mitalic${e}[23m ${e}[4munder${e}[24m ${e}[4:3mcurly${e}[4:0m ${e}[21mdbl${e}[24m ${e}[5mblink${e}[25m ${e}[6mrapid${e}[25m ${e}[7minverse${e}[27m ${e}[8mhidden${e}[28m ${e}[9mstrike${e}[29m end${e}[0m"
printf 'fg16: '; for i in 0 1 2 3 4 5 6 7; do printf "${e}[3${i}mF${i}${e}[39m "; done; for i in 0 1 2 3 4 5 6 7; do printf "${e}[9${i}mB${i}${e}[39m "; done; echo
printf 'bg16: '; for i in 0 1 2 3 4 5 6 7; do printf "${e}[4${i}m b${i} ${e}[49m"; done; for i in 0 1 2 3 4 5 6 7; do printf "${e}[10${i}m B${i} ${e}[49m"; done; echo
printf 'c256: '; for i in 16 21 46 196 208 226 231 244 255; do printf "${e}[38;5;${i}mf${i}${e}[39m ${e}[48;5;${i}m b${i} ${e}[49m "; done; echo
echo "tc;: ${e}[38;2;255;100;0mTRUE-FG${e}[39m ${e}[48;2;10;120;200mTRUE-BG${e}[49m"
echo "tc:: ${e}[38:2::255:100:0mCOLON-FG${e}[39m ${e}[48:2::10:120:200mCOLON-BG${e}[49m ${e}[38:2:255:100:0mCOLON-NOCS${e}[39m ${e}[38:5:208mCOLON256${e}[39m"
echo "ul-color: ${e}[4;58;2;255;0;0mred-underline${e}[59;24m"
echo "combo: ${e}[1;3;4;38;5;81;48;5;236mbold-italic-ul-on-236${e}[0m after-reset"
echo "osc8: ${e}]8;;https://example.com/path?a=1${e}\\LINK-ST${e}]8;;${e}\\ plain ${e}]8;id=x;https://example.org/b${e}\\LINK-BEL-less${e}]8;;${e}\\ and bel ${e}]8;;https://example.net/c${b}LINK-BEL${e}]8;;${b} tail"
echo "other: ${e}]0;title-set${b}after-osc0 after-csi ${e}(Bcharset ${e}[?25h"
echo "SGR-SAMPLE-END"
