# -------------------------------------------------------------------------------------------------
# ps_calibrate.tcl: find the status-TX phase window and set vio_ps_target clear of it (step 2a).
#
# Why: the TIpcieUS master mis-receives our status words in a ~1 ns window of the TX phase, and the
# window moves on every status-TX reset or bitstream load. See coda notes/HANDOFF.md.
#
# Use (Hardware Manager on lbnlmoller, device programmed, ti_test_top.ltx loaded):
#   source <this file>                 ;# defines the procs, changes nothing
#   ps_calibrate                       ;# scan 0..896 by 16, then set the best phase
#   ps_calibrate -step 8 -dwell 2400   ;# finer scan
# The node must send a stream of crate IDs during the whole scan: in the notebook, start
# crate_stream(200) FIRST (counts 0,1,2,... every 0.3 s for 200 s, then restores 0xDA), then run
# ps_calibrate within ~30 s. The scan takes ~2.5 min at the default step. A stream that starts or
# stops during the scan shows up as a false bad step.
# The master must be idle (no run): Download done, no Prestart/Go. Reads the master with
# ~/cameron/tipus_link (read-only).
#
# A step is bad if, while at that phase, the master's crate ID did anything but count up by one
# (lost or corrupted words), or stood still for longer than 3 words. The chosen phase is the one
# farthest (around the 896-step circle) from every bad step.
# -------------------------------------------------------------------------------------------------

set ::psc(tipus_link) [file normalize ~/cameron/tipus_link]

proc psc_probes {} {
    set vio [lindex [get_hw_vios -of_objects [current_hw_device] -filter {CELL_NAME =~ "*u_vio*"}] 0]
    if {$vio eq ""} { error "no vio_ti found: program the device and load the .ltx" }
    set ::psc(vio) $vio
    foreach n {vio_ps_target s_tx ps_pos} {
        set p [get_hw_probes -of_objects $vio -filter "NAME == $n"]
        if {[llength $p] != 1} { error "probe $n not found (got '$p')" }
        set ::psc($n) $p
    }
}

proc psc_out {p v} {
    set d [expr {([get_property WIDTH $p] + 3) / 4}]
    set_property OUTPUT_VALUE_RADIX HEX $p
    set_property OUTPUT_VALUE [format "%0${d}X" [expr {$v & ((1 << (4*$d)) - 1)}]] $p
    commit_hw_vio $p
}

proc psc_in {p} {
    refresh_hw_vio $::psc(vio)
    set_property INPUT_VALUE_RADIX HEX $p
    return [get_property INPUT_VALUE $p]
}

# Sample the master's crate ID n times at 0.1 s (tipus_link prints a header, then one line each).
proc psc_sample {n} {
    set out [exec $::psc(tipus_link) 0.1 $n]
    set ids {}
    foreach line [split $out "\n"] {
        if {[regexp {^\S+\s+0x([0-9a-fA-F]{8})\s} $line -> w]} { lappend ids [expr {([scan $w %x] >> 8) & 0xFF}] }
    }
    return $ids
}

# Judge one step's samples. Returns {ok nchanges reason}.
proc psc_judge {ids} {
    set changes 0; set run 1; set prev ""
    set longest 0; set first_run 1
    foreach v $ids {
        if {$prev eq ""} { set prev $v; continue }
        if {$v == $prev} { incr run; continue }
        if {$v != (($prev + 1) & 0xFF)} { return [list 0 $changes [format "jump %02x->%02x" $prev $v]] }
        incr changes
        if {!$first_run && $run > $longest} { set longest $run }
        set first_run 0; set run 1; set prev $v
    }
    # a held value of more than ~3 words (9 samples) inside the step means words were lost
    if {$longest > 9} { return [list 0 $changes "held $longest samples"] }
    return [list 1 $changes ""]
}

# Circular distance on 0..period-1
proc psc_cdist {a b period} {
    set d [expr {abs($a - $b) % $period}]
    return [expr {min($d, $period - $d)}]
}

# Pick the target farthest from every bad step. Returns {target margin}.
proc psc_choose {bad period} {
    if {[llength $bad] == 0} { return [list "" ""] }
    set best ""; set bestd -1
    for {set t 0} {$t < $period} {incr t} {
        set d $period
        foreach b $bad { set d [expr {min($d, [psc_cdist $t $b $period])}] }
        if {$d > $bestd} { set bestd $d; set best $t }
    }
    return [list $best $bestd]
}

proc ps_calibrate {args} {
    array set o {-step 16 -dwell 2400 -period 896}
    array set o $args
    psc_probes
    set n [expr {max(10, $o(-dwell) / 100)}]     ;# samples per step (tipus_link sample = 0.1 s)
    puts "ps_calibrate: s_tx=[psc_in $::psc(s_tx)] (want 0F7), scanning 0..$o(-period) by $o(-step), $n samples/step"
    set bad {}; set nchg 0; set nsteps 0
    for {set t 0} {$t <= $o(-period)} {incr t $o(-step)} {
        psc_out $::psc(vio_ps_target) $t
        set ids [psc_sample $n]
        lassign [psc_judge $ids] ok c why
        incr nchg $c; incr nsteps
        if {!$ok} { lappend bad [expr {$t % $o(-period)}] }
        puts [format "  step %4d  %s  (%d changes) %s" $t [expr {$ok ? "ok " : "BAD"}] $c $why]
    }
    if {$nchg < $nsteps * 3} {
        psc_out $::psc(vio_ps_target) 0
        error "too few crate-ID changes ($nchg in $nsteps steps): is crate_stream() running? Phase left at 0."
    }
    lassign [psc_choose $bad $o(-period)] target margin
    if {$target eq ""} {
        psc_out $::psc(vio_ps_target) 0
        puts "ps_calibrate: no bad step found (window between steps, or absent). Phase set to 0; try -step 8."
        return 0
    }
    # signed target nearest 0 for readability: same phase modulo one word
    if {$target > $o(-period) / 2} { set target [expr {$target - $o(-period)}] }
    psc_out $::psc(vio_ps_target) $target
    after 500
    puts "ps_calibrate: bad steps {$bad}; set vio_ps_target = $target ([format %.2f [expr {$target*0.017857}]] ns),\
          margin $margin steps ([format %.2f [expr {$margin*0.017857}]] ns) to the nearest bad step;\
          ps_pos=[psc_in $::psc(ps_pos)]"
    return $target
}
