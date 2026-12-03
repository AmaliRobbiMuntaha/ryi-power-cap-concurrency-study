# Slide versions of Figures 2-4 (16:9 slides). Usage: Rscript make_figures_slides.R master_run_summary.csv out_v2 figures_slides
# Every figure is drawn at its final on-slide size (inches), so font sizes below are real points on the slide:
# panel titles (a)/(b) 18 pt, placed below the graphs, axis titles 16 pt, tick labels / legend 14 pt, in-plot annotations 13-14 pt (slide body text: 24-28 pt).
# Fig. 2 has its two panels side by side; Fig. 4 has them stacked vertically (7.5 x 5.6 in). Needs ggplot2, dplyr, readr, tidyr, patchwork, jsonlite.
suppressMessages({library(ggplot2); library(dplyr); library(readr); library(tidyr); library(patchwork)})
args <- commandArgs(trailingOnly = TRUE)
master <- if (length(args) >= 1) args[1] else "master_run_summary.csv"
outv2  <- if (length(args) >= 2) args[2] else "out_v2"
figdir <- if (length(args) >= 3) args[3] else "figures_slides"
dir.create(figdir, showWarnings = FALSE, recursive = TRUE)
W <- 11.0                                   # figure width in inches (fits the template's safe content area)
mm <- function(pt) pt / ggplot2::.pt        # points -> geom_text size
m  <- read_csv(master, show_col_types = FALSE, col_types = cols(cond = col_character(), .default = col_guess()))
mn <- m %>% filter(phase == "main", probe == 0, qc_ok == 1)
pr <- m %>% filter(probe == 1, qc_ok == 1)
cond_lab <- c(`15` = "15 W", `25` = "25 W", `25f` = "25f (2.1 GHz)")
arms <- c("baseline", "wrap0", "ryi_read", "ryi_write", "ryi_all", "legacy_ryi")
pal  <- c(baseline = "#000000", wrap0 = "#0072B2", ryi_read = "#009E73", ryi_write = "#D55E00", ryi_all = "#CC79A7", legacy_ryi = "#E69F00")
shp  <- c(baseline = 16, wrap0 = 15, ryi_read = 17, ryi_write = 18, ryi_all = 8, legacy_ryi = 4)
th <- theme_bw(base_size = 14) + theme(panel.grid.minor = element_blank(), strip.background = element_rect(fill = "grey92"),
  axis.text = element_text(size = 14, colour = "black"), axis.title = element_text(size = 16),
  plot.caption = element_text(size = 18, face = "bold", hjust = .5, margin = margin(t = 4)), plot.caption.position = "panel", legend.text = element_text(size = 14), legend.title = element_text(size = 14),
  plot.margin = margin(4, 8, 4, 4))
save2 <- function(p, name, w, h) ggsave(file.path(figdir, paste0(name, ".png")), p, width = w, height = h, dpi = 300, bg = "white")

qp <- function(d) {
  f <- glm(lost_updates ~ 1 + offset(log(expected_updates)), family = quasipoisson, data = d)
  s <- sqrt(vcov(f)[1, 1]); b <- coef(f)
  tibble(rate = exp(b) * 1000, lo = exp(b - 1.96 * s) * 1000, hi = exp(b + 1.96 * s) * 1000)
}
wilson <- function(x, n, z = 1.96) { p <- x / n; c0 <- (p + z^2 / (2 * n)) / (1 + z^2 / n); h <- z * sqrt(p * (1 - p) / n + z^2 / (4 * n^2)) / (1 + z^2 / n); tibble(p = 100 * p, lo = 100 * (c0 - h), hi = 100 * (c0 + h)) }
dodge <- position_dodge(width = .75)
xl <- c(`15 W` = "15 W", `25 W` = "25 W", `25f (2.1 GHz)` = "25f\n(2.1 GHz)")

# ---------------- Figure 2: two panels side by side ----------------
cells <- mn %>% group_by(cond, arm) %>% group_modify(~qp(.x)) %>% ungroup()
fa <- mn %>% group_by(cond, arm) %>% summarise(x = sum(any_fault), n = n(), .groups = "drop") %>% rowwise() %>% mutate(w = list(wilson(x, n))) %>% unnest(w)
prep <- function(d) d %>% mutate(cond = factor(cond, names(cond_lab), cond_lab), arm = factor(arm, arms))
p2a <- ggplot(prep(cells), aes(cond, rate, colour = arm, shape = arm)) + geom_errorbar(aes(ymin = lo, ymax = hi), width = .25, position = dodge, linewidth = .7) +
  geom_point(position = dodge, size = 3) + scale_colour_manual(values = pal, name = "Arm") + scale_shape_manual(values = shp, name = "Arm") + scale_x_discrete(labels = xl) +
  labs(x = NULL, y = "Lost updates per 1,000", caption = "(a) Lost-update rate") + th
p2b <- ggplot(prep(fa), aes(cond, p, colour = arm, shape = arm)) + geom_errorbar(aes(ymin = lo, ymax = hi), width = .25, position = dodge, linewidth = .7) +
  geom_point(position = dodge, size = 3) + scale_colour_manual(values = pal, name = "Arm") + scale_shape_manual(values = shp, name = "Arm") + scale_x_discrete(labels = xl) + coord_cartesian(ylim = c(0, 100)) +
  labs(x = NULL, y = "Runs with a fault (%)", caption = "(b) Fault status") + th
f2 <- (p2a | p2b) + plot_layout(guides = "collect") & theme(legend.position = "top") & guides(colour = guide_legend(nrow = 1), shape = guide_legend(nrow = 1))
save2(f2, "fig2_cells", W, 4.5)

# ---------------- Figure 3: forest ----------------
fp <- function(x) ifelse(x >= .1, sprintf("%.2f", x), ifelse(x >= .01, sprintf("%.3f", x), sprintf("%.4f", x)))
dec <- read_csv(file.path(outv2, "decomposition.csv"), show_col_types = FALSE, col_types = cols(cond = col_character(), .default = col_guess())) %>%
  extract(RR, c("rr", "lo", "hi"), "([0-9.]+) \\[([0-9.]+), ([0-9.]+)\\]", convert = TRUE)
dec <- dec %>% mutate(label = paste0(cond_lab[cond], ": ", sub(" \\[.*\\]", "", sub(" \\[rand\\(\\) lock\\]", "", contrast))), panel = "Secondary", sig = holm_p < .05, ptxt = paste0(fp(p), " / ", fp(holm_p))) %>% select(label, rr, lo, hi, panel, sig, ptxt)
prim <- jsonlite::fromJSON(file.path(outv2, "primary.json"))$primary
Pd <- mn %>% filter(cond %in% c("15", "25"), arm %in% c("baseline", "ryi_all"))
fi <- glm(lost_updates ~ (cond == "25") * (arm == "ryi_all") + offset(log(expected_updates)), family = quasipoisson, data = Pd)
b <- coef(fi)[4]; s <- sqrt(vcov(fi)[4, 4]); stopifnot(abs(exp(b) - prim$ratio) < 1e-3)
pooled <- read_csv(file.path(outv2, "exploratory_pooled.csv"), show_col_types = FALSE)
lab_p <- c("wrapper loaded (wrap0 vs baseline)" = "Pooled: wrap0 vs baseline", "read-site yield (ryi_read)" = "Pooled: ryi_read", "write-site yield (ryi_write)" = "Pooled: ryi_write")
fd <- bind_rows(tibble(label = "Interaction: 25 W vs 15 W (ratio of RRs)", rr = exp(b), lo = exp(b - 1.96 * s), hi = exp(b + 1.96 * s), panel = "Primary", sig = FALSE, ptxt = paste0(fp(prim$p), " / n.a.")),
                dec, pooled %>% transmute(label = lab_p[term], rr = RR, lo = lo, hi = hi, panel = "Pooled", sig = p < .05, ptxt = paste0(fp(p), " / n.a."))) %>%
  mutate(panel = factor(panel, c("Primary", "Secondary", "Pooled")), label = factor(label, rev(unique(label))), hl = ifelse(sig, "Holm p < 0.05", "not significant"))
for (NOPOOL in c(FALSE, TRUE)) {
  fd_use <- if (NOPOOL) fd %>% filter(panel != "Pooled") %>% mutate(panel = droplevels(panel)) else fd
  f3 <- ggplot(fd_use, aes(rr, label, colour = hl)) + geom_vline(xintercept = 1, linetype = 2, linewidth = .5, colour = "grey40") +
    geom_errorbarh(aes(xmin = lo, xmax = hi), height = .3, linewidth = .7) + geom_point(size = 3) +
    scale_colour_manual(values = c("not significant" = "black", "Holm p < 0.05" = "#D55E00"), name = NULL) +
    scale_x_log10(breaks = c(.5, 1, 2), labels = c("0.5", "1", "2")) +
    facet_grid(panel ~ ., scales = "free_y", space = "free_y") +
    geom_text(aes(x = 2.7, label = ptxt), colour = "black", size = mm(13), hjust = 0, show.legend = FALSE) +
    geom_text(data = tibble(panel = factor("Primary", levels(fd_use$panel)), label = factor("Interaction: 25 W vs 15 W (ratio of RRs)", levels(fd_use$label)), rr = 2.7, hl = "not significant", ptxt = "p / Holm p"),
              aes(x = rr, label = ptxt), colour = "black", size = mm(13), hjust = 0, vjust = -1.1, fontface = "bold", show.legend = FALSE) +
    coord_cartesian(xlim = c(.42, 2.4), clip = "off") +
    labs(x = "Rate ratio (log scale, 95% CI)", y = NULL) + th +
    theme(legend.position = "bottom", strip.text.y = element_blank(), plot.margin = margin(18, 120, 4, 4))
  save2(f3, ifelse(NOPOOL, "fig3_forest_nopool", "fig3_forest"), W, ifelse(NOPOOL, 4.6, 5.0))
}

# ---- Fig. 3 key-rows version: fewer rows, larger text (for the slide; all 15 contrasts stay in the paper) ----
keep <- c("Interaction: 25 W vs 15 W (ratio of RRs)", "25f (2.1 GHz): ryi_write vs baseline", "25f (2.1 GHz): ryi_all vs baseline", "15 W: ryi_all vs baseline", "25 W: ryi_all vs baseline",
          "Pooled: wrap0 vs baseline", "Pooled: ryi_read", "Pooled: ryi_write")
fk <- fd %>% filter(as.character(label) %in% keep) %>% mutate(label = factor(as.character(label), rev(keep)), panel = droplevels(panel))
fk$label <- factor(sub("Interaction: 25 W vs 15 W \\(ratio of RRs\\)", "Interaction (ratio of RRs)", as.character(fk$label)), rev(sub("Interaction: 25 W vs 15 W \\(ratio of RRs\\)", "Interaction (ratio of RRs)", keep)))
f3k <- ggplot(fk, aes(rr, label, colour = hl)) + geom_vline(xintercept = 1, linetype = 2, linewidth = .6, colour = "grey40") +
  geom_errorbarh(aes(xmin = lo, xmax = hi), height = .3, linewidth = .9) + geom_point(size = 4) +
  scale_colour_manual(values = c("not significant" = "black", "Holm p < 0.05" = "#D55E00"), name = NULL) +
  scale_x_log10(breaks = c(.5, 1, 2), labels = c("0.5", "1", "2")) +
  facet_grid(panel ~ ., scales = "free_y", space = "free_y") +
  geom_text(aes(x = 2.7, label = ptxt), colour = "black", size = mm(16), hjust = 0, show.legend = FALSE) +
  geom_text(data = tibble(panel = factor("Primary", levels(fk$panel)), label = factor("Interaction (ratio of RRs)", levels(fk$label)), rr = 2.7, hl = "not significant", ptxt = "p / Holm p"),
            aes(x = rr, label = ptxt), colour = "black", size = mm(16), hjust = 0, vjust = -1.2, fontface = "bold", show.legend = FALSE) +
  coord_cartesian(xlim = c(.42, 2.4), clip = "off") + labs(x = "Rate ratio (log scale, 95% CI)", y = NULL) + th +
  theme(legend.position = "bottom", strip.text.y = element_blank(), axis.text = element_text(size = 16, colour = "black"), axis.title = element_text(size = 18),
        legend.text = element_text(size = 16), plot.margin = margin(22, 150, 4, 4))
save2(f3k, "fig3_forest_key", 10.5, 4.6)

# ---------------- Figure 4: window and frequency, side by side ----------------
bz <- mn %>% group_by(cond) %>% summarise(mhz = mean(bzy_mhz_mean), .groups = "drop")
w <- pr %>% filter(arm %in% c("baseline", "ryi_all")) %>% mutate(cond = factor(cond, names(cond_lab), cond_lab), arm = factor(arm, c("baseline", "ryi_all")))
cyc <- pr %>% filter(arm == "baseline") %>% group_by(cond) %>% summarise(cyc = median(gap_p50_ns * bzy_mhz_mean / 1000), .groups = "drop") %>% mutate(cond = factor(cond, names(cond_lab), cond_lab))
p4a <- ggplot(w, aes(cond, gap_mean_ns, fill = arm)) + geom_boxplot(width = .6, outlier.shape = NA, linewidth = .5, position = position_dodge(.7)) +
  geom_point(position = position_jitterdodge(jitter.width = .1, dodge.width = .7), size = 1.2, alpha = .6) +
  geom_text(data = cyc, aes(cond, 285, label = sprintf("~%.0f cycles", cyc)), inherit.aes = FALSE, size = mm(14)) +
  scale_fill_manual(values = c(baseline = "grey85", ryi_all = "#CC79A7"), name = NULL) + scale_x_discrete() + coord_cartesian(ylim = c(270, 700)) +
  labs(x = NULL, y = "Mean window (ns)", caption = "(a) Window per probe run") + th + theme(legend.position = c(.02, .99), legend.justification = c(0, 1), legend.direction = "horizontal", legend.background = element_blank())
ny <- mn %>% filter(arm %in% c("baseline", "wrap0")) %>% group_by(cond) %>% group_modify(~qp(.x)) %>% left_join(bz, by = "cond") %>% mutate(lab = ifelse(cond == "25f", "25f", cond_lab[cond]))
p4b <- ggplot(ny, aes(mhz, rate)) + geom_errorbar(aes(ymin = lo, ymax = hi), width = 30, linewidth = .7) + geom_point(size = 3.5) +
  geom_text(aes(label = lab), nudge_y = .13, nudge_x = ifelse(ny$cond == "25f", 120, 0), size = mm(14)) +
  scale_x_reverse(breaks = c(3000, 2700, 2400, 2100)) + expand_limits(y = c(0, 0.75)) +
  labs(x = "Busy frequency (MHz); faster to the left", y = "Lost updates / 1,000", caption = "(b) Loss rate vs. frequency") + th
f4 <- p4a / p4b + plot_layout(heights = c(1.1, 1))   # panels stacked vertically
save2(f4, "fig4_window_frequency", 7.5, 5.6)
cat("slide figures written to", figdir, "\n")
