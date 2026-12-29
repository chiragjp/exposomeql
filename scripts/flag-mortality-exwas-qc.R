#!/usr/bin/env Rscript
# Mark the rows of the already-computed mortality ExWAS tables that the data
# cannot answer, without refitting anything.
#
# The stored tables were computed before the variability check existed, so they
# contain hazard ratios for exposures that are at their detection-limit fill
# value for all but a handful of people: prosulfuron (URXPRO), URX2DC with
# HR 0.000 and p 1e-109, and others like them. Those rows are reported as
# findings by mortality_search today.
#
# This script reads each exposure's values once, counts how much it actually
# varies, applies the same rules the compute scripts now apply, and writes the
# reason into a new `qc` column on both tables. Nothing is deleted and no model
# is refitted: a flagged row keeps its numbers and stops being reported.
#
# Reading every exposure's values takes a couple of hours, so the variability
# counts are cached; later runs re-apply the rules in seconds.
#
# Usage:
#   Rscript scripts/flag-mortality-exwas-qc.R            # write the flags
#   Rscript scripts/flag-mortality-exwas-qc.R --dry-run  # report, change nothing
#   Rscript scripts/flag-mortality-exwas-qc.R --refresh  # re-read the data, ignoring the cache

suppressPackageStartupMessages({
  library(DBI)
  library(RSQLite)
})

source(file.path(dirname(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)[1])), "mortality-exwas-qc.R"))

args <- commandArgs(trailingOnly = TRUE)
DRY <- "--dry-run" %in% args
REFRESH <- "--refresh" %in% args
cache_path <- Sys.getenv("MORTALITY_QC_CACHE", unset = "data/mortality_exwas_variability.csv")

nhanespewas_path <- Sys.getenv("NHANESPEWAS_PATH", unset = file.path(dirname(getwd()), "nhanespewas"))
if (file.exists(file.path(nhanespewas_path, "DESCRIPTION")) && requireNamespace("devtools", quietly = TRUE)) {
  suppressPackageStartupMessages(devtools::load_all(nhanespewas_path, quiet = TRUE))
} else {
  suppressPackageStartupMessages(library(nhanespewas))
}

db_path <- Sys.getenv("EXPOSOMEQL_DB_PATH", unset = "data/nhanes_031725.sqlite")
cat("[mortality-qc] Database:", db_path, "\n")
con <- connect_pewas_data(db_path)
out_con <- dbConnect(SQLite(), db_path)

has_col <- function(tab, col) col %in% dbGetQuery(out_con, sprintf("PRAGMA table_info(%s)", tab))$name
tables <- c("mortality_exwas", "mortality_exwas_causes")
tables <- tables[vapply(tables, function(t) nrow(dbGetQuery(out_con, sprintf("SELECT name FROM sqlite_master WHERE type='table' AND name='%s'", t))) > 0, logical(1))]
if (!length(tables)) stop("neither mortality_exwas nor mortality_exwas_causes exists; run the compute scripts first")
for (t in tables) {
  for (cl in c("n_distinct INTEGER", "n_nonmodal INTEGER", "n_nonmodal_events INTEGER", "qc TEXT")) {
    nm <- sub(" .*", "", cl)
    if (!has_col(t, nm) && !DRY) dbExecute(out_con, sprintf("ALTER TABLE %s ADD COLUMN %s", t, cl))
  }
}

mort <- dbGetQuery(con, "SELECT SEQN, eligstat, mortstat, permth_int FROM mortality")
mort <- mort[mort$eligstat == 1 & !is.na(mort$permth_int) & mort$permth_int > 0, ]
mort$event <- ifelse(is.na(mort$mortstat), 0, as.integer(mort$mortstat == 1))

exposures <- unique(unlist(lapply(tables, function(t) dbGetQuery(out_con, sprintf("SELECT DISTINCT exposure FROM %s WHERE exposure IS NOT NULL", t))$exposure)))
cat("[mortality-qc] Exposures to check:", length(exposures), "\n")

yr2s <- c("1999"="A","2001"="B","2003"="C","2005"="D","2007"="E","2009"="F","2011"="G","2013"="H","2015"="I","2017"="J")
cache <- if (!REFRESH && file.exists(cache_path)) {
  cat("[mortality-qc] Variability cache:", cache_path, "\n")
  utils::read.csv(cache_path, stringsAsFactors = FALSE)
} else data.frame(exposure = character(), n_distinct = integer(), n_nonmodal = integer(), n_nonmodal_events = integer(), stringsAsFactors = FALSE)
cached <- function(expo) {
  r <- cache[cache$exposure == expo, , drop = FALSE]
  if (!nrow(r)) return(NULL)
  list(n_distinct = r$n_distinct[1], n_nonmodal = r$n_nonmodal[1], n_nonmodal_events = r$n_nonmodal_events[1])
}
write_cache <- function(measured) {
  if (!length(measured)) return(invisible(NULL))
  rows <- do.call(rbind, measured)
  keep <- cache[!cache$exposure %in% rows$exposure, names(rows), drop = FALSE]
  dir.create(dirname(cache_path), showWarnings = FALSE, recursive = TRUE)
  utils::write.csv(rbind(keep, rows), cache_path, row.names = FALSE)
}

flagged <- list()
measured <- list()
t0 <- Sys.time()
for (i in seq_along(exposures)) {
  expo <- exposures[i]
  vary <- cached(expo)
  if (is.null(vary)) vary <- tryCatch({
    tab_info <- get_table_names_for_varname(con, expo)
    cycles <- sort(unique(yr2s[as.character(tab_info$Begin.Year)])); cycles <- cycles[!is.na(cycles)]
    vals <- c(); evs <- c()
    for (s in cycles) {
      tab_obj <- tryCatch(get_tables(expo, expo, s, con), error = function(e) NULL)
      if (is.null(tab_obj) || is.null(tab_obj$merged_tab) || !nrow(tab_obj$merged_tab)) next
      d <- merge(tab_obj$merged_tab, mort[, c("SEQN", "event")], by = "SEQN")
      v <- suppressWarnings(as.numeric(d[[expo]]))
      keep <- !is.na(v) & v > 0
      vals <- c(vals, v[keep]); evs <- c(evs, d$event[keep])
    }
    if (!length(vals)) NULL else exposure_variability(vals, evs)
  }, error = function(e) NULL)

  if (!is.null(vary)) measured[[length(measured) + 1]] <- data.frame(exposure = expo, n_distinct = vary$n_distinct, n_nonmodal = vary$n_nonmodal, n_nonmodal_events = vary$n_nonmodal_events, stringsAsFactors = FALSE)
  reason <- if (is.null(vary)) NA_character_ else mortality_qc_reason(vary)
  for (t in tables) {
    has_cause <- "cause_label" %in% dbListFields(out_con, t)
    rows <- dbGetQuery(out_con, sprintf("SELECT rowid, log_hr, hr_lower, hr_upper, p_value, n_events%s FROM %s WHERE exposure = ?",
                                        if (has_cause) ", cause_label" else "", t), params = list(expo))
    if (!nrow(rows)) next
    for (r in seq_len(nrow(rows))) {
      # n_events is the count for THIS row's outcome, which for a cause-specific
      # row is far smaller than the all-cause count in n_nonmodal_events.
      why <- if (!is.na(reason)) reason else if (is.null(vary)) NA_character_ else
        mortality_qc_reason(vary, log_hr = rows$log_hr[r], hr_lower = rows$hr_lower[r],
                            hr_upper = rows$hr_upper[r], p_value = rows$p_value[r],
                            n_events = rows$n_events[r],
                            outcome = if (has_cause) tolower(rows$cause_label[r]) else NA_character_)
      if (is.na(why) && is.na(rows$p_value[r])) why <- "not estimated: the model returned no hazard ratio for this exposure"
      if (!DRY) {
        dbExecute(out_con, sprintf("UPDATE %s SET n_distinct = ?, n_nonmodal = ?, n_nonmodal_events = ?, qc = ? WHERE rowid = ?", t),
                  params = list(if (is.null(vary)) NA_integer_ else vary$n_distinct,
                                if (is.null(vary)) NA_integer_ else vary$n_nonmodal,
                                if (is.null(vary)) NA_integer_ else vary$n_nonmodal_events,
                                why, rows$rowid[r]))
      }
      if (!is.na(why)) flagged[[length(flagged) + 1]] <- data.frame(table = t, exposure = expo, p_value = rows$p_value[r], hr_lower = rows$hr_lower[r], reason = why, stringsAsFactors = FALSE)
    }
  }
  if (i %% 50 == 0) {
    cat(sprintf("[mortality-qc] %d/%d checked, %.1f min\n", i, length(exposures), as.numeric(difftime(Sys.time(), t0, units = "mins"))))
    write_cache(measured)  # a long pass can be interrupted; keep what has been read
  }
}

write_cache(measured)
if (length(measured)) cat("[mortality-qc] Variability counts cached in", cache_path, "\n")

flag_tab <- if (length(flagged)) do.call(rbind, flagged) else data.frame()
cat(sprintf("\n[mortality-qc] %s %d rows of %s\n", if (DRY) "Would flag" else "Flagged", nrow(flag_tab), paste(tables, collapse = " and ")))
if (nrow(flag_tab)) {
  cat("\nBy reason:\n"); print(table(sub(":.*", "", flag_tab$reason)))
  sig <- flag_tab[!is.na(flag_tab$p_value) & flag_tab$p_value < 0.05, ]
  cat(sprintf("\n%d of them were being reported as nominally significant findings. The 20 most significant:\n", nrow(sig)))
  print(utils::head(sig[order(sig$p_value), c("table", "exposure", "p_value", "reason")], 20))
}
dbDisconnect(out_con)
disconnect_pewas_data(con)
