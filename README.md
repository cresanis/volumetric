# Volume-Trend Order Block Engine — MT5 Expert Advisor

`VolumeTrendOrderBlockEngine.mq5` is a standalone MetaTrader 5 Expert Advisor that
reproduces the TradingView Pine Script v6 indicator
**"Volume-Trend Order Block Engine [BigBeluga]"** *exactly*, and layers a
professional trading engine on top of it.

The indicator math is **not** modified. The EA only adds order execution and
trade management driven by the indicator's own signals.

## Fidelity — what is reproduced line-by-line

| Pine element | MQL5 reproduction |
|---|---|
| `custom_atr = ta.sma(high-low, st_len)` | `CalcCustomAtr()` — simple average of `high-low`, **not** `iATR`. |
| Custom Supertrend bands + persistence + trend switching + `trend_stop` | `ProcessBar()` — same band-locking and `prevSuperTrend == prevUpperBand` logic. |
| `ta.pivotlow` / `ta.pivothigh` (left = right = `pivot_len`) | `IsPivotLow()` / `IsPivotHigh()` — strict on both sides, confirmed `pivot_len` bars later. |
| Order Block top/bottom (`min/max(open,close) ± custom_atr`) | `ProcessBar()` OB blocks. |
| Overlap rejection | `IsOverlapping()`. |
| `get_window_volume_ratio()` | `WindowVolumeRatio()` — same `i = 0..pivot_len` loop. |
| Split price / buy% / sell% | Identical formula. |
| `ta.crossover` / `ta.crossunder` retests + volume/trend/marketChange/confirmed filters | Retest block in `ProcessBar()`. |
| Delete-on-break | Same `high < active_bot` / `low > active_top` test. |
| Trend line + cloud + OB boxes + Buy/Sell % + retest crosses | `DrawObjects()`. |

Everything is evaluated **on closed bars only** (`IsNewBar` in `OnTick`), exactly
mirroring Pine's bar-by-bar execution model.

> **Data-feed note:** TradingView and your MT5 broker are different data feeds.
> Bar values and (tick) volume can differ between them, so plotted results may
> differ numerically even though the *calculation logic here is identical*. The
> EA uses the platform tick volume, which matches TradingView's default volume
> for FX symbols.

## Added trading engine (on top of the indicator)

- Entries on the indicator's bullish/bearish retest signals, gated by trend,
  active OB direction, spread, max-open-trades and trading hours.
- When several order blocks are live, the **strongest** (highest Buy% for longs /
  Sell% for shorts) is used for stop placement.
- Dynamic SL priority: Supertrend → OB edge → last swing → ATR buffer.
- Trend-following exits (close on Supertrend flip), Supertrend trailing stop,
  break-even at 1R, optional partial TP.
- Risk-% or fixed-lot position sizing.
- Professional on-chart dashboard.

## Install

1. Copy `VolumeTrendOrderBlockEngine.mq5` to `MQL5/Experts/`.
2. Compile in MetaEditor (no external libraries, DLLs or custom indicators
   required).
3. Attach to a chart and enable **AutoTrading**.

Inputs mirror the TradingView indicator (same order, names and defaults), with an
extra **EA Settings** / **Trade Tuning** group for execution.
