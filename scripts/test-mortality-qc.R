#!/usr/bin/env Rscript
# What the mortality quality check must and must not flag.
# Usage: Rscript scripts/test-mortality-qc.R

source(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[1])), "mortality-exwas-qc.R"))

fails <- 0L
check <- function(label, expect_flag, n_distinct, n_nonmodal, n_nonmodal_events, log_hr = NA_real_, lo = NA_real_, hi = NA_real_, p = NA_real_, n_events = NA_integer_, outcome = NA_character_) {
  r <- mortality_qc_reason(list(n_distinct = n_distinct, n_nonmodal = n_nonmodal, n_nonmodal_events = n_nonmodal_events), log_hr, lo, hi, p, n_events, outcome)
  ok <- if (expect_flag) !is.na(r) else is.na(r)
  if (!ok) fails <<- fails + 1L
  cat(sprintf("%s %-34s %s\n", if (ok) "ok  " else "FAIL", label, if (is.na(r)) "clean" else r))
}

cat("Real findings that must survive (well measured, large effect, tiny p):\n")
# cotinine and cadmium against all-cause mortality: Chirag's own published result
check("cotinine -> death", FALSE, 3844, 37467, 6070, 0.282, 1.25, 1.42, 8.8e-69)
check("cadmium -> death", FALSE, 432, 38991, 6908, 0.308, 1.30, 1.44, 1.7e-51)
check("total activity -> death", FALSE, 10249, 41533, 5834, -0.179, 0.80, 0.89, 2.9e-31)
check("hydroxycotinine -> death", FALSE, 345, 47506, 7579, -0.198, 0.78, 0.87, 2.5e-31)
check("lead -> death", FALSE, 969, 41651, 7202, 0.124, 1.09, 1.18, 2.2e-09)
# categorical exposures have few values by design, not because of a detection limit
# PAQ_work_met: three levels, but 10,894 people vary and 2,982 of them died
check("3-level work activity", FALSE, 3, 10894, 2982, -0.100, 0.85, 0.95, 1e-40)
check("5-level, 8000 varying", FALSE, 5, 8200, 1400, 0.150, 1.08, 1.22, 1e-12)
# a cause-specific row with enough deaths of that cause
check("cadmium -> cancer death", FALSE, 432, 38991, 6908, 0.387, 1.28, 1.69, 1e-10, 1420, "cancer")
# a large effect is credible where the outcome is large: smoking and lung cancer
check("large effect, 2000 deaths", FALSE, 3844, 37467, 6070, 1.700, 3.9, 7.4, 1e-30, 2000, "cancer")

cat("\nRows the data cannot answer, which must be flagged:\n")
# URXPRO as measured: 3 values, 1,477 people varying, 347 deaths, p 7.1e-46 -
# a herbicide marker with three values is not a dose-response whatever its p
check("prosulfuron (URXPRO)", TRUE, 3, 1477, 347, -0.223, 0.76, 0.84, 7.1e-46)
check("sulfosulfuron (URXSSF)", TRUE, 4, 1581, 371, -0.248, 0.74, 0.82, 1.5e-54)
check("LBXVNB, 5 values", TRUE, 5, 3664, 170, -0.300, 0.70, 0.85, 2.1e-99)
check("near-constant, 25 varying", TRUE, 4, 25, 2, 3.0, 0.5, 90, 1e-40)
check("few deaths among varying", TRUE, 900, 5000, 8, 0.2, 0.9, 1.6, 0.2)
check("degenerate fit (URX2DC)", TRUE, 800, 40000, 5000, 17.8, 0.0001, 1e9, 1e-120)
check("tiny p, thin measurement", TRUE, 60, 120, 15, 0.9, 1.4, 3.1, 1e-45)
check("CI over 4 orders", TRUE, 700, 30000, 4000, 1.0, 0.001, 50, 0.04)
# the all-cause events check passed these on 101 deaths while the cause had 15:
# n_nonmodal_events is all-cause and is the same on every row of an exposure
check("LBXVIPB kidney, 15 deaths", TRUE, 900, 2663, 101, -1.085, 0.28, 0.41, 3.5e-81, 15, "kidney disease")
check("LBXMR1 kidney, 7 deaths", TRUE, 900, 2583, 270, 2.266, 4.2, 22.1, 1.2e-07, 7, "kidney disease")
check("URXMTO stroke, 56 deaths", TRUE, 900, 1755, 300, -3.689, 0.01, 0.06, 5.5e-31, 56, "cerebrovascular disease")
check("49 cause deaths", TRUE, 900, 20000, 3000, 0.3, 1.1, 1.6, 1e-04, 49, "diabetes")

cat(sprintf("\n%s\n", if (fails == 0L) "All checks passed." else sprintf("%d CHECKS FAILED", fails)))
quit(status = if (fails == 0L) 0L else 1L)
