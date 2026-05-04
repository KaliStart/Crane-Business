# Crane-Business

Machinery Rental Business Accounting

## MT5 Expert Advisor — `CraneTrendline500`

`MQL5/Experts/CraneTrendline500.mq5` automates the "$500/Day Trading Plan":

1. **Trend on H1** — long when fast EMA > slow EMA, short when fast < slow.
2. **Trendline touch on M5** — auto-fitted through the two most recent
   qualifying swing pivots (lows for uptrend, highs for downtrend).
3. **Trigger candle** — Hammer or Engulfing in the trade direction.
4. **Confirmation** — 8 EMA crossover on the just-closed M5 bar.
5. **Exit** — fixed `TakeProfitPips` (10–20 range) and `StopLossPips`
   (or ATR-based stop if `UseATRStop=true`).

### Risk controls

- `RiskPercent=1.0` — lot size derived from stop distance, equity, and
  broker tick value/size; clamped to `volume_min`/`volume_step`/`volume_max`.
- `MaxDailyLosses=2` — once two losing deals close on the current server
  day, no new entries until the next day.
- `MaxSpreadPips=2.0`, `OnePositionPerSymbol=true` — clean-setups guards.

### Install

1. Copy `MQL5/Experts/CraneTrendline500.mq5` into your MT5 data folder
   (`File → Open Data Folder → MQL5/Experts/`).
2. In MetaEditor, open the file and press **F7** to compile.
3. In MT5, drag `CraneTrendline500` from the Navigator onto an **M5** chart
   of your symbol. Enable **AutoTrading**.

### Backtest

Strategy Tester → `CraneTrendline500` → symbol (e.g. EURUSD) → M5 →
"Every tick based on real ticks" → date range of choice → defaults work as
a starting point. Tune `StopLossPips` / `TakeProfitPips` /
`TrendlineTouchPips` per symbol.

### Multi-account ("trade copier") note

The strategy plan multiplies the daily target across 5 accounts via a trade
copier. That is a **platform-level** setup — MT5 Signals subscription, a
copier MetaTrader add-on (Local Trade Copier, MT4-to-MT5 copier, etc.), or a
broker-side master/slave config. The EA runs the strategy on whichever
account it is attached to; replication across accounts is configured outside
the EA.
