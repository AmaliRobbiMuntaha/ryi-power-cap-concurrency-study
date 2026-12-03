# Figures 2-4 of the paper (Study 2). Usage:  Rscript make_figures_v6.R master_run_summary.csv out_v2 figures   (writes PNG, 600 dpi; Fig. 4 panels stacked; panel titles (a)/(b) below the graphs)
# Needs: ggplot2, dplyr, readr, tidyr, patchwork.  Inputs written by analysis/analyze_v2.py and analysis/analyze_exploratory_v2.py.
suppressMessages({library(ggplot2); library(dplyr); library(readr); library(tidyr); library(patchwork)})
args <- commandArgs(trailingOnly = TRUE)
master <- if (length(args) >= 1) args[1] else "master_run_summary.csv"
outv2  <- if (length(args) >= 2) args[2] else "out_v2"
figdir <- if (length(args) >= 3) args[3] else "figures"
dir.create(figdir, showWarnings = FALSE, recursive = TRUE)
m  <- read_csv(master, show_col_types = FALSE, col_types = cols(cond = col_character(), .default = col_guess()))
mn <- m %>% filter(phase == "main", probe == 0, qc_ok == 1)
pr <- m %>% filter(probe == 1, qc_ok == 1)
cond_lab <- c(`15` = "15 W", `25` = "25 W", `25f` = "25f (2.1 GHz)")
arms <- c("baseline", "wrap0", "ryi_read", "ryi_write", "ryi_all", "legacy_ryi")
pal  <- c(baseline = "#000000", wrap0 = "#0072B2", ryi_read = "#009E73", ryi_write = "#D55E00", ryi_all = "#CC79A7", legacy_ryi = "#E69F00")
shp  <- c(baseline = 16, wrap0 = 15, ryi_read = 17, ryi_write = 18, ryi_all = 8, legacy_ryi = 4)
th <- theme_bw(base_size = 8) + theme(panel.grid.minor = element_blank(), strip.background = element_rect(fill = "grey92"), plot.margin = margin(3, 5, 3, 3))
save2 <- function(p, name, w, h) ggsave(file.path(figdir, paste0(name, ".png")), p, width = w, height = h, dpi = 600, bg = "white")  # PNG only (600 dpi)

qp <- function(d) {                              # quasi-Poisson rate per 1,000 updates, Wald 95% CI
  f <- glm(lost_updates ~ 1 + offset(log(expected_updates)), family = quasipoisson, data = d)
  s <- sqrt(vcov(f)[1, 1]); b <- coef(f)
  tibble(rate = exp(b) * 1000, lo = exp(b - 1.96 * s) * 1000, hi = exp(b + 1.96 * s) * 1000)
}
wilson <- function(x, n, z = 1.96) { p <- x / n; c0 <- (p + z^2 / (2 * n)) / (1 + z^2 / n); h <- z * sqrt(p * (1 - p) / n + z^2 / (4 * n^2)) / (1 + z^2 / n); tibble(p = 100 * p, lo = 100 * (c0 - h), hi = 100 * (c0 + h)) }
dodge <- position_dodge(width = .75)

# ---------------- Figure 2: cells ----------------
cells <- mn %>% group_by(cond, arm) %>% group_modify(~qp(.x)) %>% ungroup()
fa <- mn %>% group_by(cond, arm) %>% summarise(x = sum(any_fault), n = n(), .groups = "drop") %>% rowwise() %>% mutate(w = list(wilson(x, n))) %>% unnest(w)
prep <- function(d) d %>% mutate(cond = factor(cond, names(cond_lab), cond_lab), arm = factor(arm, arms))
p2a <- ggplot(prep(cells), aes(cond, rate, colour = arm, shape = arm)) + geom_errorbar(aes(ymin = lo, ymax = hi), width = .25, position = dodge, linewidth = .35) +
  geom_point(position = dodge, size = 1.7) + scale_colour_manual(values = pal, name = "Arm") + scale_shape_manual(values = shp, name = "Arm") +
  labs(x = NULL, y = "Lost updates per 1,000", caption = "(a) Lost-update rate (quasi-Poisson 95% CI)") + th + theme(plot.caption = element_text(size = 7, face = "bold", hjust = .5, margin = margin(t = 2)), plot.caption.position = "panel")
p2b <- ggplot(prep(fa), aes(cond, p, colour = arm, shape = arm)) + geom_errorbar(aes(ymin = lo, ymax = hi), width = .25, position = dodge, linewidth = .35) +
  geom_point(position = dodge, size = 1.7) + scale_colour_manual(values = pal, name = "Arm") + scale_shape_manual(values = shp, name = "Arm") + coord_cartesian(ylim = c(0, 100)) +
  labs(x = "Condition", y = "Runs with a fault (%)", caption = "(b) Fault status (Wilson 95% CI)") + th + theme(plot.caption = element_text(size = 7, face = "bold", hjust = .5, margin = margin(t = 2)), plot.caption.position = "panel")
f2 <- (p2a / p2b) + plot_layout(guides = "collect") & theme(legend.position = "top", legend.key.size = unit(.3, "cm"), legend.text = element_text(size = 6), legend.title = element_text(size = 6))
save2(f2, "fig2_cells", 3.45, 4.2)

# ---------------- Figure 3: forest ----------------
fp <- function(x) ifelse(x >= .1, sprintf("%.2f", x), ifelse(x >= .01, sprintf("%.3f", x), sprintf("%.4f", x)))
dec <- read_csv(file.path(outv2, "decomposition.csv"), show_col_types = FALSE, col_types = cols(cond = col_character(), .default = col_guess())) %>%
  extract(RR, c("rr", "lo", "hi"), "([0-9.]+) \\[([0-9.]+), ([0-9.]+)\\]", convert = TRUE)
keep <- c("15|wrap0 vs baseline", "15|ryi_write vs wrap0", "15|ryi_read vs wrap0 [negative control]", "15|ryi_all vs baseline",
          "25|wrap0 vs baseline", "25|ryi_write vs wrap0", "25|ryi_read vs wrap0 [negative control]", "25|ryi_all vs baseline", "25|legacy_ryi vs ryi_all [rand() lock]",
          "25f|ryi_all vs baseline", "25f|ryi_write vs baseline")
dec <- dec %>% mutate(key = paste(cond, contrast, sep = "|")) %>%
  mutate(label = paste0(cond_lab[cond], ": ", sub(" \\[.*\\]", "", sub(" \\[rand\\(\\) lock\\]", "", contrast))), panel = "Secondary", sig = holm_p < .05, ptxt = paste0(fp(p), " / ", fp(holm_p))) %>% select(label, rr, lo, hi, panel, sig, ptxt)
prim <- jsonlite::fromJSON(file.path(outv2, "primary.json"))$primary
# ratio of rate ratios and its CI are printed by analyze_v2.py; the CI is recomputed here from the 4-cell quasi-Poisson model
Pd <- mn %>% filter(cond %in% c("15", "25"), arm %in% c("baseline", "ryi_all"))
fi <- glm(lost_updates ~ (cond == "25") * (arm == "ryi_all") + offset(log(expected_updates)), family = quasipoisson, data = Pd)
b <- coef(fi)[4]; s <- sqrt(vcov(fi)[4, 4]); stopifnot(abs(exp(b) - prim$ratio) < 1e-3)
pooled <- read_csv(file.path(outv2, "exploratory_pooled.csv"), show_col_types = FALSE)
lab_p <- c("wrapper loaded (wrap0 vs baseline)" = "Pooled: wrap0 vs baseline", "read-site yield (ryi_read)" = "Pooled: ryi_read", "write-site yield (ryi_write)" = "Pooled: ryi_write")
fd <- bind_rows(tibble(label = "Interaction: 25 W vs 15 W (ratio of RRs)", rr = exp(b), lo = exp(b - 1.96 * s), hi = exp(b + 1.96 * s), panel = "Primary", sig = FALSE, ptxt = paste0(fp(prim$p), " / n.a.")),
                dec, pooled %>% transmute(label = lab_p[term], rr = RR, lo = lo, hi = hi, panel = "Pooled", sig = p < .05 / 1, ptxt = paste0(fp(p), " / n.a."))) %>%
  mutate(panel = factor(panel, c("Primary", "Secondary", "Pooled")), label = factor(label, rev(unique(label))),
         hl = ifelse(sig, "p < 0.05 (see caption)", "not significant"))
for (NOPOOL in c(FALSE, TRUE)) {   # fig3_forest.png (with pooled panel) and fig3_forest_nopool.png (without)
fd_use <- if (NOPOOL) fd %>% filter(panel != "Pooled") %>% mutate(panel = droplevels(panel)) else fd
f3 <- ggplot(fd_use, aes(rr, label, colour = hl)) + geom_vline(xintercept = 1, linetype = 2, linewidth = .3, colour = "grey40") +
  geom_errorbarh(aes(xmin = lo, xmax = hi), height = .25, linewidth = .35) + geom_point(size = 1.6) +
  scale_colour_manual(values = c("not significant" = "black", "p < 0.05 (see caption)" = "#D55E00"), name = NULL) +
  scale_x_log10(breaks = c(.5, .7, 1, 1.5, 2, 3), labels = c("0.5", "0.7", "1", "1.5", "2", "3")) +
  facet_grid(panel ~ ., scales = "free_y", space = "free_y") + labs(x = "Rate ratio (log scale, 95% CI)", y = NULL) + th + theme(legend.position = "bottom", legend.text = element_text(size = 6), strip.text.y = element_text(size = 6, angle = 0)) + guides(colour = guide_legend(nrow = 1))
f3 <- f3 + geom_text(aes(x = 2.75, label = ptxt), colour = "black", size = 1.9, hjust = 0, show.legend = FALSE) +
  coord_cartesian(xlim = c(.42, 2.4), clip = "off") + theme(plot.margin = margin(4, 52, 4, 4), strip.text.y = element_blank()) +
  labs(x = "Rate ratio (log scale, 95% CI)")
save2(f3, ifelse(NOPOOL, "fig3_forest_nopool", "fig3_forest"), 3.45, ifelse(NOPOOL, 4.7, 5.6))
}

# ---------------- Figure 4: window and frequency ----------------
bz <- mn %>% group_by(cond) %>% summarise(mhz = mean(bzy_mhz_mean), .groups = "drop")
w <- pr %>% filter(arm %in% c("baseline", "ryi_all")) %>% left_join(pr %>% filter(arm == "baseline") %>% group_by(cond) %>% summarise(mhz = mean(bzy_mhz_mean), .groups = "drop"), by = "cond") %>%
  mutate(cond = factor(cond, names(cond_lab), cond_lab), arm = factor(arm, c("baseline", "ryi_all")))
cyc <- pr %>% filter(arm == "baseline") %>% group_by(cond) %>% summarise(cyc = median(gap_p50_ns * bzy_mhz_mean / 1000), .groups = "drop") %>% mutate(cond = factor(cond, names(cond_lab), cond_lab))
p4a <- ggplot(w, aes(cond, gap_mean_ns, fill = arm)) + geom_boxplot(width = .6, outlier.shape = NA, linewidth = .3, position = position_dodge(.7)) +
  geom_point(position = position_jitterdodge(jitter.width = .1, dodge.width = .7), size = .6, alpha = .6) +
  geom_text(data = cyc, aes(cond, 280, label = sprintf("~%.0f cycles", cyc)), inherit.aes = FALSE, size = 2.3) +
  scale_fill_manual(values = c(baseline = "grey85", ryi_all = "#CC79A7"), name = NULL) + coord_cartesian(ylim = c(270, 700)) +
  labs(x = NULL, y = "Mean window per run (ns)", caption = "(a) Window per probe run") + th + theme(legend.position = c(.02, .99), legend.justification = c(0, 1), legend.direction = "horizontal", legend.background = element_blank(), plot.caption = element_text(size = 7, face = "bold", hjust = .5, margin = margin(t = 2)), plot.caption.position = "panel", legend.key.size = unit(.3, "cm"), legend.text = element_text(size = 6))
ny <- mn %>% filter(arm %in% c("baseline", "wrap0")) %>% group_by(cond) %>% group_modify(~qp(.x)) %>% left_join(bz, by = "cond") %>% mutate(lab = cond_lab[cond])
p4b <- ggplot(ny, aes(mhz, rate)) + geom_errorbar(aes(ymin = lo, ymax = hi), width = 30, linewidth = .35) + geom_point(size = 2) + geom_text(aes(label = ifelse(cond == "25f", "25f", lab)), nudge_y = .1, nudge_x = ifelse(ny$cond == "25f", 110, 0), size = 2.3) +
  scale_x_reverse(breaks = c(3000, 2700, 2400, 2100)) + expand_limits(y = c(0, 0.75)) +
  labs(x = "Busy frequency (MHz); faster to the left", y = "Lost updates per 1,000 (no-yield arms)", caption = "(b) Loss rate versus frequency") + th + theme(plot.caption = element_text(size = 7, face = "bold", hjust = .5, margin = margin(t = 2)), plot.caption.position = "panel")
f4 <- p4a / p4b + plot_layout(heights = c(1.1, 1))   # panels stacked vertically (single column)
save2(f4, "fig4_window_frequency", 3.45, 5.0)
cat("figures written to", figdir, "\n")
