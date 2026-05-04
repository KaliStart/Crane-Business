//+------------------------------------------------------------------+
//|                                       CraneTrendline500.mq5      |
//|  $500/Day Trading Plan automated as an MT5 Expert Advisor.       |
//|                                                                  |
//|  Strategy:                                                        |
//|    1H -> identify trend (EMA fast vs slow)                       |
//|    5M -> wait for trendline touch (auto-fit through swings)      |
//|    Trigger: Hammer or Engulfing candle                           |
//|    Confirm: 8 EMA crossover                                       |
//|    Exit:    10-20 pips                                            |
//|                                                                   |
//|  Risk:                                                            |
//|    1% per trade (lot size derived from stop distance)             |
//|    2 losses in a day -> halt entries until next server day        |
//|    Spread / one-position-per-symbol guards                        |
//+------------------------------------------------------------------+
#property copyright "CraneTrendline500"
#property version   "1.00"

#include <Trade/Trade.mqh>

//============================== Inputs ==============================

input group "Trend filter (1H)"
input int      TrendFastEMA        = 8;       // Fast EMA on H1
input int      TrendSlowEMA        = 21;      // Slow EMA on H1

input group "Trendline (5M)"
input int      SwingLookback       = 20;      // Bars each side for swing pivots
input double   TrendlineTouchPips  = 3.0;     // Touch tolerance in pips

input group "Candlestick trigger"
input bool     UseHammer           = true;
input bool     UseEngulfing        = true;
input double   WickBodyRatio       = 2.0;     // Hammer wick >= ratio * body
input double   EngulfMinBodyPips   = 2.0;     // Min body size for engulfing

input group "EMA confirmation (5M)"
input int      ConfirmEMA          = 8;       // EMA period for crossover

input group "Targets"
input double   TakeProfitPips      = 15.0;    // 10-20 pip range
input double   StopLossPips        = 10.0;
input bool     UseATRStop          = false;
input int      ATRPeriod           = 14;
input double   ATRMultStop         = 1.5;

input group "Risk"
input double   RiskPercent         = 1.0;     // % of equity per trade

input group "Daily circuit breaker"
input int      MaxDailyLosses      = 2;       // Halt after N losses today

input group "Hygiene"
input double   MaxSpreadPips       = 2.0;
input bool     OnePositionPerSymbol= true;
input long     MagicNumber         = 500500;
input int      Slippage            = 10;

//============================== Globals =============================

CTrade   trade;

int      hTrendFast = INVALID_HANDLE;   // H1 fast EMA
int      hTrendSlow = INVALID_HANDLE;   // H1 slow EMA
int      hConfirm   = INVALID_HANDLE;   // M5 EMA8
int      hATR       = INVALID_HANDLE;   // M5 ATR (optional)

datetime lastBarTime = 0;
double   pipSize     = 0.0;             // 1 pip in price units

enum TrendDir { TREND_NONE = 0, TREND_UP = 1, TREND_DOWN = -1 };

//+------------------------------------------------------------------+
//| Helper: pip size for 3/5-digit brokers                           |
//+------------------------------------------------------------------+
double ComputePipSize()
{
   const int digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);
   const double point = SymbolInfoDouble(_Symbol, SYMBOL_POINT);
   return (digits == 3 || digits == 5) ? point * 10.0 : point;
}

//+------------------------------------------------------------------+
//| OnInit                                                            |
//+------------------------------------------------------------------+
int OnInit()
{
   if(TrendFastEMA <= 0 || TrendSlowEMA <= 0 || TrendFastEMA >= TrendSlowEMA)
   {
      Print("Invalid trend EMA periods (fast must be < slow, both > 0).");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(ConfirmEMA <= 0 || SwingLookback <= 1)
   {
      Print("Invalid ConfirmEMA or SwingLookback.");
      return INIT_PARAMETERS_INCORRECT;
   }
   if(StopLossPips <= 0.0 || TakeProfitPips <= 0.0)
   {
      Print("StopLossPips and TakeProfitPips must be > 0.");
      return INIT_PARAMETERS_INCORRECT;
   }

   pipSize = ComputePipSize();

   hTrendFast = iMA(_Symbol, PERIOD_H1, TrendFastEMA, 0, MODE_EMA, PRICE_CLOSE);
   hTrendSlow = iMA(_Symbol, PERIOD_H1, TrendSlowEMA, 0, MODE_EMA, PRICE_CLOSE);
   hConfirm   = iMA(_Symbol, PERIOD_M5, ConfirmEMA,   0, MODE_EMA, PRICE_CLOSE);
   if(UseATRStop)
      hATR = iATR(_Symbol, PERIOD_M5, ATRPeriod);

   if(hTrendFast == INVALID_HANDLE || hTrendSlow == INVALID_HANDLE ||
      hConfirm == INVALID_HANDLE || (UseATRStop && hATR == INVALID_HANDLE))
   {
      Print("Failed to create indicator handles.");
      return INIT_FAILED;
   }

   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints((ulong)Slippage);
   trade.SetTypeFillingBySymbol(_Symbol);

   return INIT_SUCCEEDED;
}

//+------------------------------------------------------------------+
//| OnDeinit                                                          |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   if(hTrendFast != INVALID_HANDLE) IndicatorRelease(hTrendFast);
   if(hTrendSlow != INVALID_HANDLE) IndicatorRelease(hTrendSlow);
   if(hConfirm   != INVALID_HANDLE) IndicatorRelease(hConfirm);
   if(hATR       != INVALID_HANDLE) IndicatorRelease(hATR);
}

//+------------------------------------------------------------------+
//| New M5 bar gate                                                   |
//+------------------------------------------------------------------+
bool IsNewM5Bar()
{
   const datetime t = iTime(_Symbol, PERIOD_M5, 0);
   if(t == 0 || t == lastBarTime) return false;
   lastBarTime = t;
   return true;
}

//+------------------------------------------------------------------+
//| Trend detection on H1                                             |
//+------------------------------------------------------------------+
TrendDir DetectTrend1H()
{
   double fast[1], slow[1];
   if(CopyBuffer(hTrendFast, 0, 1, 1, fast) <= 0) return TREND_NONE;
   if(CopyBuffer(hTrendSlow, 0, 1, 1, slow) <= 0) return TREND_NONE;
   if(fast[0] > slow[0]) return TREND_UP;
   if(fast[0] < slow[0]) return TREND_DOWN;
   return TREND_NONE;
}

//+------------------------------------------------------------------+
//| Find two most recent swing pivots and project the line           |
//|   direction = TREND_UP   -> swing lows (support)                  |
//|   direction = TREND_DOWN -> swing highs (resistance)              |
//| Returns projected price at bar shift `atShift`, or 0.0 if none.   |
//+------------------------------------------------------------------+
double FindTrendline5M(TrendDir direction, int atShift)
{
   const int barsToScan = SwingLookback * 6 + 10;
   MqlRates r[];
   ArraySetAsSeries(r, true);
   const int copied = CopyRates(_Symbol, PERIOD_M5, 0, barsToScan, r);
   if(copied < SwingLookback * 2 + 3) return 0.0;

   int p1 = -1, p2 = -1;
   for(int i = SwingLookback + 1; i < copied - SwingLookback; i++)
   {
      bool isPivot = true;
      for(int k = 1; k <= SwingLookback && isPivot; k++)
      {
         if(direction == TREND_UP)
         {
            if(r[i].low >= r[i-k].low || r[i].low >= r[i+k].low) isPivot = false;
         }
         else
         {
            if(r[i].high <= r[i-k].high || r[i].high <= r[i+k].high) isPivot = false;
         }
      }
      if(!isPivot) continue;
      if(p1 == -1)      { p1 = i; }
      else if(p2 == -1) { p2 = i; break; }
   }
   if(p1 == -1 || p2 == -1) return 0.0;

   const double y1 = (direction == TREND_UP) ? r[p1].low : r[p1].high;
   const double y2 = (direction == TREND_UP) ? r[p2].low : r[p2].high;
   const int    x1 = p1;
   const int    x2 = p2;
   if(x2 == x1) return 0.0;

   // Slope per bar; p2 is the older pivot (higher index in series-true array).
   const double slope = (y1 - y2) / (double)(x2 - x1);
   return y1 + slope * (double)(x1 - atShift);
}

//+------------------------------------------------------------------+
//| Trendline touch test against the just-closed bar (shift 1)        |
//+------------------------------------------------------------------+
bool IsTouch(TrendDir direction, double projected)
{
   if(projected <= 0.0) return false;
   const double tol = TrendlineTouchPips * pipSize;
   const double low  = iLow(_Symbol,  PERIOD_M5, 1);
   const double high = iHigh(_Symbol, PERIOD_M5, 1);
   if(direction == TREND_UP)   return MathAbs(low  - projected) <= tol;
   return                          MathAbs(high - projected) <= tol;
}

//+------------------------------------------------------------------+
//| Candlestick patterns on bar `shift`                               |
//+------------------------------------------------------------------+
bool IsHammer(int shift, bool bullish)
{
   const double o = iOpen(_Symbol,  PERIOD_M5, shift);
   const double c = iClose(_Symbol, PERIOD_M5, shift);
   const double h = iHigh(_Symbol,  PERIOD_M5, shift);
   const double l = iLow(_Symbol,   PERIOD_M5, shift);
   const double body = MathAbs(c - o);
   if(body <= 0.0) return false;
   const double upperWick = h - MathMax(o, c);
   const double lowerWick = MathMin(o, c) - l;
   if(bullish)
      return (lowerWick >= WickBodyRatio * body) && (upperWick <= body);
   return    (upperWick >= WickBodyRatio * body) && (lowerWick <= body);
}

bool IsEngulfing(int shift, bool bullish)
{
   const double o1 = iOpen(_Symbol,  PERIOD_M5, shift);
   const double c1 = iClose(_Symbol, PERIOD_M5, shift);
   const double o2 = iOpen(_Symbol,  PERIOD_M5, shift + 1);
   const double c2 = iClose(_Symbol, PERIOD_M5, shift + 1);
   const double body1 = MathAbs(c1 - o1);
   if(body1 < EngulfMinBodyPips * pipSize) return false;
   if(bullish)
      return (c2 < o2) && (c1 > o1) && (c1 >= o2) && (o1 <= c2);
   return    (c2 > o2) && (c1 < o1) && (c1 <= o2) && (o1 >= c2);
}

//+------------------------------------------------------------------+
//| EMA8 crossover on the just-closed M5 bar                          |
//+------------------------------------------------------------------+
bool IsEMA8Crossover(TrendDir direction)
{
   double ema[2];
   if(CopyBuffer(hConfirm, 0, 1, 2, ema) <= 0) return false;
   // ema[0] is for bar shift 2 (older), ema[1] is for bar shift 1 (newer).
   const double emaPrev = ema[0];
   const double emaCurr = ema[1];
   const double closePrev = iClose(_Symbol, PERIOD_M5, 2);
   const double closeCurr = iClose(_Symbol, PERIOD_M5, 1);
   if(direction == TREND_UP)
      return (closePrev <= emaPrev) && (closeCurr > emaCurr);
   return    (closePrev >= emaPrev) && (closeCurr < emaCurr);
}

//+------------------------------------------------------------------+
//| Lot sizing from stop distance and risk %                          |
//+------------------------------------------------------------------+
double CalcLotSize(double stopPips)
{
   if(stopPips <= 0.0 || RiskPercent <= 0.0) return 0.0;
   const double equity    = AccountInfoDouble(ACCOUNT_EQUITY);
   const double riskMoney = equity * RiskPercent / 100.0;

   const double tickValue = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_VALUE);
   const double tickSize  = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);
   if(tickValue <= 0.0 || tickSize <= 0.0) return 0.0;

   const double pipValuePerLot = tickValue * (pipSize / tickSize);
   const double rawLots = riskMoney / (stopPips * pipValuePerLot);

   const double minLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   const double maxLot  = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   const double stepLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);
   if(stepLot <= 0.0) return 0.0;

   double lots = MathFloor(rawLots / stepLot) * stepLot;
   if(lots < minLot) return 0.0;             // under-funded; skip rather than over-risk
   if(lots > maxLot) lots = maxLot;
   return NormalizeDouble(lots, 2);
}

//+------------------------------------------------------------------+
//| Daily-loss circuit breaker                                        |
//+------------------------------------------------------------------+
int CountTodaysLosses()
{
   const datetime startOfDay = iTime(_Symbol, PERIOD_D1, 0);
   if(!HistorySelect(startOfDay, TimeCurrent())) return 0;

   int losses = 0;
   const int total = HistoryDealsTotal();
   for(int i = 0; i < total; i++)
   {
      const ulong ticket = HistoryDealGetTicket(i);
      if(ticket == 0) continue;
      if((long)HistoryDealGetInteger(ticket, DEAL_MAGIC) != MagicNumber) continue;
      if(HistoryDealGetString(ticket, DEAL_SYMBOL) != _Symbol) continue;
      if((ENUM_DEAL_ENTRY)HistoryDealGetInteger(ticket, DEAL_ENTRY) != DEAL_ENTRY_OUT) continue;
      const double profit = HistoryDealGetDouble(ticket, DEAL_PROFIT)
                          + HistoryDealGetDouble(ticket, DEAL_SWAP)
                          + HistoryDealGetDouble(ticket, DEAL_COMMISSION);
      if(profit < 0.0) losses++;
   }
   return losses;
}

//+------------------------------------------------------------------+
//| Position bookkeeping                                              |
//+------------------------------------------------------------------+
bool HasOpenPosition()
{
   const int total = PositionsTotal();
   for(int i = 0; i < total; i++)
   {
      const ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((long)PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;
      return true;
   }
   return false;
}

//+------------------------------------------------------------------+
//| Spread guard                                                      |
//+------------------------------------------------------------------+
bool SpreadOK()
{
   const double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   const double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   if(bid <= 0.0 || ask <= 0.0) return false;
   return ((ask - bid) / pipSize) <= MaxSpreadPips;
}

//+------------------------------------------------------------------+
//| Open trade                                                        |
//+------------------------------------------------------------------+
void OpenTrade(TrendDir direction, double stopPips)
{
   const double lots = CalcLotSize(stopPips);
   if(lots <= 0.0) { Print("Lot size 0 - skipping entry."); return; }

   const double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);
   const double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   const int    digits = (int)SymbolInfoInteger(_Symbol, SYMBOL_DIGITS);

   double price, sl, tp;
   if(direction == TREND_UP)
   {
      price = ask;
      sl = NormalizeDouble(price - stopPips        * pipSize, digits);
      tp = NormalizeDouble(price + TakeProfitPips  * pipSize, digits);
      trade.Buy(lots, _Symbol, price, sl, tp, "CraneTrendline500");
   }
   else
   {
      price = bid;
      sl = NormalizeDouble(price + stopPips        * pipSize, digits);
      tp = NormalizeDouble(price - TakeProfitPips  * pipSize, digits);
      trade.Sell(lots, _Symbol, price, sl, tp, "CraneTrendline500");
   }
}

//+------------------------------------------------------------------+
//| Resolve effective stop distance in pips                           |
//+------------------------------------------------------------------+
double EffectiveStopPips()
{
   if(!UseATRStop) return StopLossPips;
   double atr[1];
   if(CopyBuffer(hATR, 0, 1, 1, atr) <= 0) return StopLossPips;
   const double pips = (atr[0] * ATRMultStop) / pipSize;
   return (pips > 0.0) ? pips : StopLossPips;
}

//+------------------------------------------------------------------+
//| OnTick                                                            |
//+------------------------------------------------------------------+
void OnTick()
{
   if(!IsNewM5Bar()) return;

   if(OnePositionPerSymbol && HasOpenPosition()) return;
   if(MaxDailyLosses > 0 && CountTodaysLosses() >= MaxDailyLosses) return;
   if(!SpreadOK()) return;

   const TrendDir trend = DetectTrend1H();
   if(trend == TREND_NONE) return;

   const double projected = FindTrendline5M(trend, 1);
   if(!IsTouch(trend, projected)) return;

   const bool bullish = (trend == TREND_UP);
   bool patternOK = false;
   if(UseHammer    && IsHammer(1, bullish))    patternOK = true;
   if(UseEngulfing && IsEngulfing(1, bullish)) patternOK = true;
   if(!patternOK) return;

   if(!IsEMA8Crossover(trend)) return;

   OpenTrade(trend, EffectiveStopPips());
}
//+------------------------------------------------------------------+
