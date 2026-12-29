# Quality control for the pre-computed mortality ExWAS tables.
#
# A survey-weighted Cox model will happily return a hazard ratio for an exposure
# that is almost never detected: after the log10 + z-score transform, a variable
# whose value is the detection-limit fill for all but a handful of people has a
# tiny number of distinct values, and a death among those few people produces an
# enormous, wholly spurious effect. Prosulfuron (URXPRO) and URX2DC (HR 0.000,
# p 1e-109) are the examples that prompted this. The model is not wrong; the
# question was never answerable from the data.
#
# These helpers are used both when the tables are computed and by
# flag-mortality-exwas-qc.R, which marks rows in tables computed before the
# check existed. A flagged row keeps its numbers; it is simply not reported as a
# finding.

`%||%` <- function(a, b) if (is.null(a)) b else a

# How much does this exposure actually vary?
exposure_variability <- function(values, events = NULL) {
  v <- values[!is.na(values)]
  if (!length(v)) return(list(n_distinct = 0L, n_nonmodal = 0L, modal_fraction = NA_real_, n_nonmodal_events = 0L))
  tab <- table(v)
  modal <- names(tab)[which.max(tab)]
  nonmodal <- v != as.numeric(modal)
  out <- list(
    n_distinct = length(tab),
    n_nonmodal = sum(nonmodal),
    modal_fraction = as.numeric(max(tab)) / length(v),
    n_nonmodal_events = NA_integer_)
  if (!is.null(events)) {
    e <- events[!is.na(values)]
    out$n_nonmodal_events <- sum(nonmodal & e == 1, na.rm = TRUE)
  }
  out
}

QC_MIN_NONMODAL <- 50L        # people whose exposure differs from the modal value
QC_MIN_DISTINCT <- 10L        # distinct measured values, but only where measurement is thin (see below)
QC_MIN_NONMODAL_EVENTS <- 10L # all-cause deaths among those people
QC_MIN_EVENTS <- 50L          # deaths OF THE OUTCOME BEING MODELLED (see below)
QC_MAX_ABS_LOG_HR <- 5        # |log HR| beyond this is not a dose-response, it is a degenerate fit
QC_LARGE_ABS_LOG_HR <- 1.5    # HR above 4.5 or below 0.22 per SD, only credible on a large outcome
QC_LARGE_EFFECT_EVENTS <- 500L
QC_THIN_NONMODAL <- 500L      # below this, an extreme p-value is a measurement artefact
QC_CATEGORICAL_NONMODAL <- 5000L  # above this (or the events below), few values means a real categorical variable
QC_CATEGORICAL_EVENTS <- 1000L
QC_MIN_P <- 1e-30             # only applied where measurement is thin: see below

# Two of these rules only make sense on thinly measured exposures.
#
# A tiny p-value is not itself a fault. Cadmium against all-cause mortality is
# p = 1.7e-51 with 38,991 people away from the modal value, 6,908 deaths among
# them and HR 1.36: that is what a real effect looks like at this sample size,
# and cotinine (HR 1.33, p 8.8e-69) likewise. Flagging on p alone removes the
# best-evidenced findings in the table and keeps the weaker ones, which is
# exactly backwards. The same p with 25 people varying is a fit failure. So the
# p-rule applies only where the measurement is thin.
#
# Few distinct values is a detection-limit artefact unless the variable really
# is categorical, and the two are told apart by how many people vary. The
# three-level physical-activity variable has 10,894 people off the modal value
# and 2,982 deaths among them; the sulfonylurea herbicide markers that produce
# p = 1e-46 off three values have 1,400-1,700 people varying and about 350
# deaths - seven times fewer. So the distinct-values rule applies unless a
# variable is varied by a genuinely population-scale number of people.

# n_nonmodal_events counts ALL-CAUSE deaths among the people whose exposure
# varies, and it is computed once per exposure, so every cause-specific row for
# an exposure carries the same number. A kidney-disease row with 15 kidney
# deaths therefore passed the events check on the strength of 101 all-cause
# deaths. That is how HR 0.338 at p = 3.5e-81 from 15 deaths (LBXVIPB, kidney)
# survived. The outcome's own event count has to be checked as well, and
# QC_MIN_EVENTS is a floor on it: these models carry eight to ten covariate
# parameters, and the usual events-per-variable rule puts the minimum around
# 50. Among cause-specific rows reported as nominally significant, 33 rest on
# fewer than 20 deaths of that cause and 101 on fewer than 50.

# NA when the row can be reported; otherwise why it cannot be.
mortality_qc_reason <- function(var, log_hr = NA_real_, hr_lower = NA_real_, hr_upper = NA_real_, p_value = NA_real_, n_events = NA_integer_, outcome = NA_character_) {
  n_nonmodal <- var$n_nonmodal %||% NA_integer_
  n_distinct <- var$n_distinct %||% NA_integer_
  n_nonmodal_events <- var$n_nonmodal_events %||% NA_integer_
  if (!is.na(n_nonmodal) && n_nonmodal < QC_MIN_NONMODAL) {
    return(sprintf("near-constant exposure: only %d people differ from the modal value (%d distinct values)", n_nonmodal, n_distinct))
  }
  thin <- !is.na(n_nonmodal) && n_nonmodal < QC_THIN_NONMODAL
  categorical <- (!is.na(n_nonmodal) && n_nonmodal >= QC_CATEGORICAL_NONMODAL) ||
    (!is.na(n_nonmodal_events) && n_nonmodal_events >= QC_CATEGORICAL_EVENTS)
  if (!is.na(n_distinct) && n_distinct < QC_MIN_DISTINCT && !categorical) {
    return(sprintf("near-constant exposure: only %d distinct measured values, varied by %d of the people measured (%d deaths among them)", n_distinct, n_nonmodal, n_nonmodal_events))
  }
  if (!is.na(n_nonmodal_events) && n_nonmodal_events < QC_MIN_NONMODAL_EVENTS) {
    return(sprintf("only %d deaths among people whose exposure varies", n_nonmodal_events))
  }
  if (!is.na(n_events) && n_events < QC_MIN_EVENTS) {
    return(sprintf("only %d %sdeaths in the models fitted", n_events,
                   if (is.na(outcome)) "" else paste0(outcome, " ")))
  }
  if (!is.na(log_hr) && abs(log_hr) > QC_MAX_ABS_LOG_HR) {
    return(sprintf("implausible fit: |log HR| = %.1f", abs(log_hr)))
  }
  # A one-SD change in a biomarker does not quadruple the hazard of death. The
  # strongest well-measured association in the all-cause table is cotinine, at
  # |log HR| 0.28; everything past 1.5 sits in the cause-specific table on a few
  # dozen deaths (URXMTO, HR 0.025 on 56 cerebrovascular deaths). So an effect
  # that large is reported only where the outcome is large enough to carry it.
  if (!is.na(log_hr) && abs(log_hr) > QC_LARGE_ABS_LOG_HR &&
      !is.na(n_events) && n_events < QC_LARGE_EFFECT_EVENTS) {
    return(sprintf("implausible fit: hazard ratio %.3g on %d %sdeaths", exp(log_hr), n_events,
                   if (is.na(outcome)) "" else paste0(outcome, " ")))
  }
  if (!is.na(hr_lower) && !is.na(hr_upper) && hr_lower > 0 && hr_upper / hr_lower > 1e4) {
    return("implausible fit: the confidence interval spans more than four orders of magnitude")
  }
  if (!is.na(hr_lower) && hr_lower == 0 && !is.na(hr_upper) && hr_upper == 0) {
    return("implausible fit: hazard ratio and both confidence limits are zero")
  }
  if (!is.na(p_value) && p_value > 0 && p_value < QC_MIN_P && thin) {
    return(sprintf("implausible fit: p = %.1e on a thinly measured exposure (%d people away from the modal value, %d distinct values)", p_value, n_nonmodal, n_distinct))
  }
  NA_character_
}
