#' Run simulations for model verification
#'
#' Execute a SWAT+ model in a fresh working directory and read outputs used
#' for water-balance, management, and plant-growth verification.
#'
#' @param project_path Path to the SWAT+ project folder (i.e. TxtInOut).
#' @param outputs Define the outputs that should be read after the simulation
#'   run. The outputs that are defined here depend on the verification steps
#'   that should be performed on the outputs.
#' @param start_date (optional) Start date of the SWAT simulation. Provided as
#'   character string in any ymd format (e.g. 'yyyy-mm-dd'), numeric value
#'   in the form yyyymmdd, or in Date format.
#' @param end_date (optional) End date of the SWAT simulation. Provided as
#'   character string in any ymd format (e.g. 'yyyy-mm-dd'), numeric value
#'   in the form yyyymmdd, or in Date format.
#' @param years_skip (optional) Integer value to define the number of simulation
#'   years that are skipped before writing SWAT model outputs.
#' @param nostress nostress parameter in the 'codes.bsn' file to activate/deactivate
#'   plant stresses for plant growth. Set \code{nostress = 0} to activate all stress
#'   factors, \code{nostress = 1} to deactivate all stress factors, and \code{nostress = 2}
#'   to deactivate nutrient plant stress while retaining other stresses.
#' @param keep_folder Keep this run's directory under `.run_verify` when TRUE.
#'   Each call uses a fresh directory. When FALSE (the default), the run and
#'   its empty `.run_verify` parent are removed even if verification fails.
#' @param hru_ids Optional positive integers selecting rows of daily HRU
#'   plant-weather output when 'plt' is requested. NULL reads all HRUs. SWAT+
#'   still writes the full daily report in the temporary run directory.
#'
#' @return Returns the simulation results for the defined output variables as a
#'   list of tibbles.
#'
#' @importFrom dplyr %>% distinct
#' @importFrom processx run
#' @importFrom stringr str_split
#' @importFrom tibble tibble
#' @export
#'
run_swat_verification <- function(project_path, outputs = c('wb', 'mgt', 'plt'),
                                  start_date = NULL, end_date = NULL,
                                  years_skip = NULL, nostress = 1,
                                  keep_folder = FALSE, hru_ids = NULL) {

  # Check settings before starting to set up '.model_run'
  ## General function input checks
  stopifnot(is.character(project_path))
  stopifnot(all(outputs %in% c('wb', 'mgt', 'plt')))
  stopifnot(is.logical(keep_folder))
  check_verification_hru_ids(hru_ids, outputs)

  run_path <- build_model_run(project_path, '/.run_verify')
  if (!keep_folder) {
    on.exit(cleanup_verification_run(run_path), add = TRUE)
  }

  set_print_prt(project_path, run_path, outputs, years_skip, start_date, end_date)
  set_time_sim(project_path, run_path, start_date, end_date)
  set_codes_bsn(run_path, nostress)

  ## Get operating system and find SWAT executable file
  os <- get_os()
  swat_exe <- find_swat_exe(project_path, os)

  msg <- run(run_os(swat_exe, os), wd = run_path,
             error_on_status = FALSE)

  if(msg$status != 0L || !grepl("Execution successfully completed", msg$stdout, fixed = TRUE)) {
    out_msg <- str_split(msg$stdout, '\r\n|\r|\n', simplify = TRUE) %>%
      .[max(1, length(.) - 10):length(.)]
    err_msg <- str_split(msg$stderr, '\r\n|\r|\n', simplify = TRUE)
    err_msg <- c(paste('SWAT exit status:', msg$status), 'Last output:', out_msg, 'Error:', err_msg)
    model_output <- err_msg
  } else {
    model_output <- read_swat_verification(run_path, outputs, hru_ids = hru_ids)
  }

  if (keep_folder) attr(model_output, "run_path") <- run_path

  return(model_output)
}

#' Read outputs from an existing SWAT+ verification run
#'
#' Recover a completed run after an output-reading error without executing SWAT+
#' again. The directory must contain the requested outputs and management inputs.
#' Large outputs are parsed in chunks, but the returned tables still require RAM.
#' This function does not change or remove the run directory. It checks unresolved
#' plant diagnostics; reading outputs alone does not certify model completion.
#' @param run_path Directory containing the existing SWAT+ outputs and inputs.
#' @param outputs Verification groups to read: `wb`, `mgt`, and/or `plt`.
#' @param hru_ids Optional positive integers selecting rows of the daily
#'   HRU plant-weather output. NULL reads all HRUs.
#' @return The same list of verification tibbles as a successful
#'   [run_swat_verification()] call.
#' @export
read_swat_verification <- function(run_path, outputs = c("wb", "mgt", "plt"), hru_ids = NULL) {
  stopifnot(is.character(run_path), length(run_path) == 1L,
            !is.na(run_path), dir.exists(run_path),
            is.character(outputs), all(outputs %in% c("wb", "mgt", "plt")))
  check_verification_hru_ids(hru_ids, outputs)
  assert_resolved_plants(run_path)
  model_output <- list()
  if ('plt' %in% outputs) {
    model_output$hru_pw_day <- SWATreadR::read_swat_output(
      file.path(run_path, 'hru_pw_day.txt'), hru_ids = hru_ids
    ) %>% lwr
  }
  if ('wb' %in% outputs) {
    model_output$basin_wb_day  <- read_tbl('basin_wb_day.txt', run_path, 3) %>% lwr
    model_output$basin_pw_day  <- read_tbl('basin_pw_day.txt', run_path, 3) %>% lwr
    model_output$basin_wb_aa   <- read_wb_aa(run_path) %>% lwr
    model_output$basin_aqu_aa  <- read_tbl('basin_aqu_aa.txt',  run_path, 3) %>% lwr
    # model_output$basin_cha_aa  <- read_tbl('basin_sd_cha_aa.txt',  run_path, 3) %>% lwr
    model_output$hru_wb_aa <- read_tbl('hru_wb_aa.txt', run_path, 3) %>% lwr
    if (file.exists(file.path(run_path, "recall_yr.txt"))) {
      model_output$recall_yr <- read_tbl('recall_yr.txt', run_path, 3) %>% lwr
    }
    if (file.exists(file.path(run_path, "exco_om.exc"))) {
      model_output$exco_om <- read_tbl('exco_om.exc', run_path, 2) %>% lwr
    }
  }
  if ('mgt' %in% outputs) {
    model_output$mgt_out <- read_mgt(run_path) %>% lwr
    model_output$mgt_sch <- read_sch(run_path) %>% lwr

    hru_data <- read_tbl('hru-data.hru', run_path, 2) %>% lwr
    landuse_lum <- read_tbl('landuse.lum', run_path, 2) %>% lwr
    model_output$lum_mgt <- left_join(hru_data,
                                      landuse_lum,
                                      by = c("lu_mgt" = 'name')) %>%
      distinct() %>%
      select(id, topo, hydro, soil, lu_mgt, plnt_com, mgt, tile)
  }
  return(model_output)
}

check_verification_hru_ids <- function(hru_ids, outputs) {
  if (is.null(hru_ids)) return(invisible(NULL))
  if (!'plt' %in% outputs || !is.numeric(hru_ids) || !length(hru_ids) ||
      any(!is.finite(hru_ids) | hru_ids < 1 | hru_ids != floor(hru_ids))) {
    stop("hru_ids must be positive integers and require the 'plt' output group.",
         call. = FALSE)
  }
}

# Remove a verification run and its parent when no other run is present.
cleanup_verification_run <- function(run_path) {
  parent_path <- dirname(run_path)
  if (dir.exists(run_path)) unlink(run_path, recursive = TRUE, force = TRUE)

  if (dir.exists(parent_path)) {
    remaining <- list.files(parent_path, all.files = TRUE, no.. = TRUE)
    if (!length(remaining)) unlink(parent_path, recursive = TRUE, force = TRUE)
  }
  invisible(!dir.exists(run_path))
}

# Stop a successful executable run when SWAT+ silently substituted plant 1 for
# plant names that it could not resolve. Revision 62 can otherwise complete and
# produce plausible-looking verification plots labelled with `agrc`.
assert_resolved_plants <- function(run_path) {
  diagnostics_path <- file.path(run_path, "diagnostics.out")
  if (!file.exists(diagnostics_path)) return(invisible(TRUE))

  diagnostics <- readLines(diagnostics_path, warn = FALSE)
  unresolved <- diagnostics[grepl("not found in plants.plt database",
                                  diagnostics, fixed = TRUE)]
  if (!length(unresolved)) return(invisible(TRUE))

  plant_names <- trimws(sub(
    ".*(?:op numb|plant numb)[[:space:]]+[0-9]+[[:space:]]+([^[:space:]]+).*",
    "\\1", unresolved, perl = TRUE
  ))
  plant_names <- sort(unique(plant_names))
  stop(
    "SWAT+ completed but could not resolve plant names in plants.plt: ",
    paste(plant_names, collapse = ", "),
    ". Migrate plants.plt to the revision 62 schema before creating reports. ",
    "Set keep_folder = TRUE only when the run directory is needed for debugging.",
    call. = FALSE
  )
}

#' Read SWAT+ output that is arranged in a tabular format (most outputs)
#' and return the read output table in a tibble format
#'
#' @param file Name of the output file that should be read.
#' @param run_path Path to the folder where simulations are performed
#' @param n_skip Integer number, how many lines to skip when reading table
#'
#' @importFrom data.table fread
#' @importFrom purrr set_names
#' @importFrom readr read_lines
#' @importFrom stringr str_trim str_split
#' @importFrom tibble tibble
#'
#' @keywords internal
#'
read_tbl <- function(file, run_path, n_skip) {
  file_path <- file.path(run_path, file)
  if (n_skip == 3L) return(SWATreadR::read_swat_output(file_path))

  col_names <- read_lines(file = file_path, skip = 1, n_max = 1, lazy = FALSE) %>%
    str_trim(.) %>%
    str_split(., '[:space:]+') %>%
    unlist()

  name_duplicate <- table(col_names) %>%
    .[. > 1]
  if(length(name_duplicate) > 0) {
    for (i in 1:length(name_duplicate)) {
      col_names[col_names == names(name_duplicate[i])] <-
        paste0(names(name_duplicate[i]), 1:name_duplicate[i])
    }
  }

  df <- withCallingHandlers(
    fread(file = file_path, skip = n_skip, header = FALSE, sep = " ",
          quote = ""),
    warning = function(w) stop("Cannot safely parse ", file, ": ",
                               conditionMessage(w), call. = FALSE)
  )

  if(ncol(df) != length(col_names)) {
    warning(paste0('Number of columns in the ',"'", file, "'", ' does not match the number of column names.
    Columns without values are dropped out. If you need these columns, please check the output file.'))
  }

  df %>%
    set_names(., col_names[c(1:ncol(df))]) %>%
    tibble(.)
}

#' Read SWAT+ management output file and return the read output in a tibble
#'
#' @param run_path Path to the folder where simulations are performed
#'
#' @importFrom dplyr %>%
#' @importFrom purrr map map_df set_names
#' @importFrom readr read_lines
#' @importFrom stringr str_trim str_split
#' @importFrom tibble as_tibble
#'
#' @keywords internal
#'
read_mgt <- function(run_path) {
  file_path <- paste0(run_path, '/mgt_out.txt')

  mgt <- SWATreadR::read_swat_mgt(file_path)
  names(mgt)[names(mgt) == "crop/fert/pest"] <- "op_typ"

  return(mgt)
}

#' Read SWAT+ management schedule file and return the read file in a tibble
#'
#' @param run_path Path to the folder where simulations are performed
#'
#' @importFrom dplyr mutate %>%
#' @importFrom purrr map map_int map_chr map2 map2_df map_df set_names
#' @importFrom readr read_lines
#' @importFrom stringr str_replace_all str_trim str_split
#' @importFrom tibble as_tibble
#'
#' @keywords internal
#'
read_sch <- function(run_path) {
  schdl_path <- paste0(run_path, '/management.sch')

  schdl <- read_lines(schdl_path, skip = 2, lazy = FALSE) %>%
    str_trim(.) %>%
    str_replace_all(., '\t', ' ') %>%
    str_split(., '[:space:]+')


  n_elem <- map_int(schdl, length)
  schdl <- schdl[n_elem != 1]
  n_elem <- map_int(schdl, length)
  schdl_def_pos <- which(n_elem == 3)

  schdl_name <- map_chr(schdl_def_pos, ~ schdl[[.x]][1])

  schdl_start <- schdl_def_pos + 1

  # avoid NA in schdl_end when there is only one schedule definition
  if (length(schdl_def_pos) > 1) {
    schdl_end <- c(schdl_def_pos[2:length(schdl_def_pos)] - 1, length(schdl))
  } else {
    schdl_end <- length(schdl)
  }

  # drop schedules with no entries instead of using dummy very large indices
  no_entry <- schdl_start > schdl_end
  if (any(no_entry)) {
    schdl_start <- schdl_start[!no_entry]
    schdl_end   <- schdl_end[!no_entry]
    schdl_name  <- schdl_name[!no_entry]
  }

  schdl_mgt <- map2(schdl_start, schdl_end, ~ schdl[.x:.y]) %>%
    map(., unlist) %>%
    map(., as_mtx_null) %>%
    map(., ~ as_tibble(.x, .name_repair = 'minimal')) %>%
    map(., ~ set_names(.x, c('op_typ', 'mon', 'day', 'hu_sch', paste0('op_data', 1:3)))) %>%
    map2_df(., schdl_name, ~ mutate(.x, schedule = .y, .before = 1))

  schdl_mgt[,c(3:5, 8)] <- map_df(schdl_mgt[,c(3:5, 8)], as.numeric)

  return(schdl_mgt)
}

#' reads and re-formats the SWAT+ soft calibration output
#'
#' @param path string to (temporary) directory
#' @keywords internal
#' @importFrom data.table fread
#' @importFrom tidyr unite
#' @importFrom dplyr %>% slice filter mutate_all tibble row_number mutate_at
#'
#' @return returns a tibble of the formatted output of the soft-cal routine
#'
read_wb_aa <- function(path) {
  result <- SWATreadR::read_swat_output(file.path(path, "basin_wb_aa.txt"))
  # Keep the older description field for callers, without treating the
  # calibration message as plant/management labels or shifting numeric fields.
  if (all(c("cal_sim", "cal_adj") %in% names(result))) {
    result$description <- paste(result$cal_sim, result$cal_adj)
  }
  result
}
