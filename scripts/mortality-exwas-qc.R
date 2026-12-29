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
QC_MIN_DISTINCT <- 10L        # distinct measured values
QC_MIN_NONMODAL_EVENTS <- 10L # deaths among those people
QC_MAX_ABS_LOG_HR <- 5        # |log HR| beyond this is not a dose-response, it is a degenerate fit
QC_MIN_P <- 1e-30             # a p-value this small in a survey Cox model of ~700 exposures is a fit failure

# NA when the row can be reported; otherwise why it cannot be.
mortality_qc_reason <- function(var, log_hr = NA_real_, hr_lower = NA_real_, hr_upper = NA_real_, p_value = NA_real_) {
  n_nonmodal <- var$n_nonmodal %||% NA_integer_
  n_distinct <- var$n_distinct %||% NA_integer_
  n_nonmodal_events <- var$n_nonmodal_events %||% NA_integer_
  if (!is.na(n_nonmodal) && n_nonmodal < QC_MIN_NONMODAL) {
    return(sprintf("near-constant exposure: only %d people differ from the modal value (%d distinct values)", n_nonmodal, n_distinct))
  }
  if (!is.na(n_distinct) && n_distinct < QC_MIN_DISTINCT) {
    return(sprintf("near-constant exposure: only %d distinct measured values", n_distinct))
  }
  if (!is.na(n_nonmodal_events) && n_nonmodal_events < QC_MIN_NONMODAL_EVENTS) {
    return(sprintf("only %d deaths among people whose exposure varies", n_nonmodal_events))
  }
  if (!is.na(log_hr) && abs(log_hr) > QC_MAX_ABS_LOG_HR) {
    return(sprintf("implausible fit: |log HR| = %.1f", abs(log_hr)))
  }
  if (!is.na(hr_lower) && !is.na(hr_upper) && hr_lower > 0 && hr_upper / hr_lower > 1e4) {
    return("implausible fit: the confidence interval spans more than four orders of magnitude")
  }
  if (!is.na(hr_lower) && hr_lower == 0 && !is.na(hr_upper) && hr_upper == 0) {
    return("implausible fit: hazard ratio and both confidence limits are zero")
  }
  if (!is.na(p_value) && p_value > 0 && p_value < QC_MIN_P) {
    return(sprintf("implausible fit: p = %.1e, far beyond what this design can support", p_value))
  }
  NA_character_
}
