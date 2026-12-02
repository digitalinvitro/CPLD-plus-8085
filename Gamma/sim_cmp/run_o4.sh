#!/bin/bash
# run_o4.sh — матрица симуляций: R / o2 / o4a / o4b на программах
# test_RAM, cmp_DISP5, cmp_monitor (старый протокол КБ) и cmp_KBv2
# (новый протокол, только o4b). До 4 заданий параллельно.
set -u
cd /home/z/my-project
IV=/home/z/my-project/tools/iverilog/root/usr/bin/iverilog
VVP=/home/z/my-project/tools/iverilog/root/usr/bin/vvp
G=/home/z/my-project/CPLD-plus-8085/Gamma
S=/home/z/my-project/scripts/cpld8085
LOG=$G/sim_cmp/logs_o4
mkdir -p "$LOG" work

JOBS="
R_o_RAM   test_cpld_8085_R.v       test_RAM    100000
R_o_DISP  test_cpld_8085_R.v       cmp_DISP5   100000
R_o_MON   test_cpld_8085_R.v       cmp_monitor 3000000
o2_o_RAM  test_cpld_8085_R_o2.v    test_RAM    100000
o2_o_DISP test_cpld_8085_R_o2.v    cmp_DISP5   100000
o2_o_MON  test_cpld_8085_R_o2.v    cmp_monitor 3000000
o4a_RAM   test_cpld_8085_R_o4a.v   test_RAM    100000
o4a_DISP  test_cpld_8085_R_o4a.v   cmp_DISP5   100000
o4a_MON   test_cpld_8085_R_o4a.v   cmp_monitor 3000000
o4b_RAM   test_cpld_8085_R_o4b.v   test_RAM    100000
o4b_DISP  test_cpld_8085_R_o4b.v   cmp_DISP5   100000
o4b_KB    test_cpld_8085_R_o4b.v   cmp_KBv2    3000000
"

: > work/o4_jobs.sh
while read -r name design prog stop; do
    [ -z "${name:-}" ] && continue
    case "$name" in o4b_*) KM="-DKB_MERGED";; *) KM="";; esac
    # ВАЖНО: \\\" в двойных кавычках echo -> \" в файле -> bash даёт
    # -DMEMFILE="..." с кавычками ВНУТРИ значения макроса (иначе
    # $readmemh получает незакавыченный путь и не компилируется).
    echo "\"$IV\" -g2005 -o /tmp/o4_$name.vvp -DTWP_REQ=10 -DCPU_ALE_W=160 -DCPU_WR_W=480 -DCPU_RD_W=480 -DCPU_WD_DLY=40 -DCPU_WD_HOLD=100 -DCPU_WR_TAIL=160 -DCPU_RD_TAIL=160 -DCPU_HABF=210 -DCPU_HONOR_HOLD -DCPU_HOLD_V3 -DDMA_MIN=4 -I $G -I $S $KM -DMEMFILE=\"\\\"scripts/memh/$prog.memh\\\"\" -DSTOP=$stop \"$S/tb_o4.v\" \"$S/sim_prims.v\" \"$G/$design\" > /tmp/o4_$name.clog 2>&1 && echo \"COMPILED $name\" && \"$VVP\" /tmp/o4_$name.vvp > \"$LOG/$name.log\" 2>&1 && echo \"RUN OK $name\" || echo \"FAIL $name\"" >> work/o4_jobs.sh
done <<< "$JOBS"

N=0
while IFS= read -r line; do
    eval "$line" &
    N=$((N+1))
    if [ $((N % 4)) -eq 0 ]; then wait; fi
done < work/o4_jobs.sh
wait

echo "ALL_DONE: $(grep -c 'RUN OK' work/o4_status.log)/12 OK"
grep -E "RUN OK|FAIL" work/o4_status.log
