# Temperature probe mapping

FanCool 1.8.12 adds an explicit, case-sensitive M3 temperature display map,
focused on the register sets observed on M3 Max. A probe is a thermal zone or a
derived firmware reading, not an assertion of one physical CPU/GPU core.

## Sources checked on 2026-11-25

- [Stats sensor definitions](https://github.com/exelban/stats/blob/064445c8eaf3f822b205554d64c4ee0877ec6665/Modules/Sensors/values.swift): reference generation-specific identifiers and M1/M2 labels. Stats' MIT notice is retained in `THIRD_PARTY_NOTICES.md`.
- [Stats explanation of thermal zones](https://github.com/exelban/stats#sensors-show-incorrect-cpugpu-core-count): sensor count is not physical core count.
- [Public M3 Max measurements](https://github.com/dkorunic/iSMC/blob/96247fde65a436dcc6f5df35625220adc57cdd5f/internal/reports/report-m3-max.txt) and [second M3 Max measurement](https://github.com/dkorunic/iSMC/blob/96247fde65a436dcc6f5df35625220adc57cdd5f/internal/reports/report-m3-max-2.txt): cross-check literal `Te`, `Tp`, `Tg` and `Tf` register identifiers and observed numeric readings.

The map is a literal list of register identifiers, not a prefix-based guess.
Unknown registers remain visible with their raw keys. No inactive placeholder
register is promoted merely because it begins with `Tp` or `Tg`.

## Display and control are separate

- M3 `Te` entries are displayed as CPU efficiency-area probes, `Tp` entries as CPU performance-area probes, and `Tg` entries as GPU probes. The exact key is part of the label.
- Sources disagree on the CPU/GPU attribution of several `Tf` registers. Listed `Tf` probes are therefore shown in the chip group as SoC probes, without a physical core number or a CPU/GPU claim.
- Newly classified M3 probes are display-only pending validation on the user's machine. M3 fan control continues to use the existing `TCMb` and `TCMz` aggregate whitelist. CPU/GPU group membership does not grant control eligibility.
- Existing M1/M2 control whitelists are preserved. M2 labels now say temperature probe rather than physical core.

## Discovery and unavailable readings

Candidate discovery checks the numeric register format, not the first value.
Zero, negative, non-finite or out-of-range temperatures are hidden for that
sample, but the candidate is retained and re-read on subsequent updates. Known
probes are tried directly even when enumeration omits them or an initial read
is unavailable. This lets sleeping GPU probes reappear without restarting the
App. Missing registers produce no fabricated rows or zero-temperature values.

Both the UI monitor and root helper use this discovery logic. Tests cover M3
grouping, exact key case, generation isolation, unchanged control eligibility,
unsupported formats, sleeping probes and recovery with a later valid reading.
Public measurements and simulated checks do not establish which probes are
available on every M3 configuration or validate new control-temperature inputs.
