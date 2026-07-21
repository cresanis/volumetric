//+------------------------------------------------------------------+
//|                             Volume-Trend Order Block Engine.mq5   |
//|         Exact MQL5 reproduction of the TradingView indicator     |
//|            "Volume-Trend Order Block Engine [BigBeluga]"          |
//|            extended with a professional trading engine.          |
//|------------------------------------------------------------------|
//| NOTE ON FIDELITY:                                                |
//|  The indicator logic below is a line-by-line reproduction of the |
//|  original Pine Script v6 source. Every calculation (custom       |
//|  Supertrend, pivots, order blocks, volume ratio, split price,    |
//|  retests and delete-on-break) is reproduced exactly, evaluated   |
//|  bar-by-bar on CLOSED bars only, mirroring Pine's execution      |
//|  model. The Expert Advisor only ADDS execution/management logic  |
//|  on top of these signals; it never alters the indicator itself.  |
//+------------------------------------------------------------------+
#property copyright "Reproduction of BigBeluga indicator + EA engine"
#property version   "1.00"

#include <Trade/Trade.mqh>

//==================================================================//
//                            INPUTS                                //
//   (Exact same order, names and default values as TradingView)    //
//==================================================================//

//--- Custom Supertrend Settings -----------------------------------
input group "Custom Supertrend Settings"
input int    InpStLen      = 50;      // Volatility SMA Length
input double InpStMult     = 3.5;     // Multiplier
input bool   InpShowFill   = true;    // Show Trend Cloud Fill

//--- Trend Cloud Settings -----------------------------------------
input group "Trend Cloud Settings"
input color  InpCloudBull  = C'0,255,204';    // Bullish Cloud Color (#00ffcc)
input color  InpCloudBear  = C'255,0,127';    // Bearish Cloud Color (#ff007f)

//--- Order Block Settings -----------------------------------------
input group "Order Block Settings"
input int    InpPivotLen      = 7;                 // Pivot Strength
input color  InpBullCol       = C'0,255,204';      // Bullish OB Color (#00ffcc)
input color  InpBearCol       = C'255,0,127';      // Bearish OB Color (#ff007f)
input color  InpTxtCol        = C'224,224,224';    // OB Text Label Color (#e0e0e0)
input bool   InpDeleteOnBreak = true;              // Delete OB on Complete Break

//--- Retest Filter Settings ---------------------------------------
input group "Retest Filter Settings"
input bool   InpShowBullRetest = true;             // Bullish Retest Signals
input double InpBullVolPct      = 50.0;            // Min Buy %
input color  InpBullSigCol      = C'0,255,204';    // Bullish Signal Color (#00ffcc)
input bool   InpShowBearRetest  = true;            // Bearish Retest Signals
input double InpBearVolPct       = 50.0;           // Min Sell %
input color  InpBearSigCol       = C'255,0,127';   // Bearish Signal Color (#ff007f)

//==================================================================//
//                        EA SETTINGS                               //
//==================================================================//
enum ENUM_TRADE_DIRECTION
  {
   TRADE_BUY_ONLY  = 0,   // BUY Only
   TRADE_SELL_ONLY = 1,   // SELL Only
   TRADE_BUY_SELL  = 2    // BUY & SELL
  };

enum ENUM_RISK_MODE
  {
   RISK_FIXED_LOTS = 0,   // Fixed Lots
   RISK_PERCENT    = 1    // Risk %
  };

input group "EA Settings"
input long                 InpMagic            = 990011;          // Magic Number
input ENUM_TRADE_DIRECTION InpDirection        = TRADE_BUY_SELL;  // Trade Direction
input int                  InpMaxOpenTrades    = 2;               // Maximum Open Trades
input double               InpMaxSpread        = 30.0;            // Maximum Spread (points)
input bool                 InpUseDynamicSL     = true;            // Use Dynamic SL
input bool                 InpUseDynamicTP     = false;           // Use Dynamic TP
input bool                 InpUseBreakEven     = true;            // Use Break Even
input bool                 InpUseTrailing      = true;            // Use Trailing Stop
input bool                 InpUsePartialTP     = false;           // Use Partial TP
input bool                 InpUseDashboard     = true;            // Use Dashboard
input ENUM_RISK_MODE       InpRiskMode         = RISK_PERCENT;    // Risk Management Mode
input double               InpRiskPercent      = 1.0;             // Risk % (per trade)
input double               InpFixedLot         = 0.10;            // Fixed Lot Size
input double               InpCommissionBuffer = 0.0;             // Commission Buffer (points)
input int                  InpSlippage         = 20;             // Slippage (points)
input bool                 InpUseTradingHours  = false;           // Use Trading Hours
input int                  InpStartHour        = 0;               // Trading Start Hour
input int                  InpEndHour          = 24;              // Trading End Hour
input bool                 InpUseNewsFilter    = false;           // News Filter (optional)
input int                  InpNewsMinutesPad   = 30;              // News Pause (minutes, optional)

//--- Break even / partial / TP tuning (extra trade logic only) ----
input group "Trade Tuning"
input double InpBreakEvenR   = 1.0;   // Break Even trigger (in R)
input double InpPartialR      = 2.0;  // Partial TP trigger (in R)
input double InpPartialPct    = 50.0; // Partial close percent
input double InpDynamicTP_R    = 3.0; // Dynamic TP target (in R)
input double InpAtrSLBuffer    = 1.0; // ATR SL buffer multiplier (fallback SL)

//==================================================================//
//                       DATA STRUCTURES                            //
//==================================================================//

//--- Order Block structure (as requested) -------------------------
struct OrderBlock
  {
   double   Top;        // Upper price bound of the OB
   double   Bottom;     // Lower price bound of the OB
   double   Split;      // Split price (buy/sell divider)
   double   BuyRatio;   // Buy volume ratio [0..1]
   double   SellRatio;  // Sell volume ratio [0..1]
   datetime Time;       // Anchor time (pivot bar time = p_idx)
   datetime EndTime;    // Right edge time (extends while active)
   bool     Bullish;    // true = bullish OB, false = bearish OB
   bool     Broken;     // Pine "active break" (delete-on-break)
   bool     Retested;   // A retest signal fired on this OB
   bool     Active;     // Pine single logic-active OB
   bool     Live;       // Not broken (used for trade selection pool)
  };

//==================================================================//
//                        GLOBAL STATE                              //
//   (Mirrors the persistent "var"/series variables of Pine)        //
//==================================================================//
CTrade         g_trade;

//--- Supertrend persistence (previous-bar finalized values) -------
double  g_prevLowerBand   = 0.0;   // nz(lower_band[1])
double  g_prevUpperBand   = 0.0;   // nz(upper_band[1])
double  g_prevTrendStop   = 0.0;   // trend_stop[1]
bool    g_prevAtrValid    = false; // (custom_atr[1] not na)
int     g_prevMarketTrend = 0;     // market_trend[1]

//--- Current-bar Supertrend outputs -------------------------------
double  g_customAtr    = 0.0;
bool    g_atrValid     = false;
double  g_upperBand    = 0.0;
double  g_lowerBand    = 0.0;
int     g_marketTrend  = 1;
double  g_trendStop    = 0.0;
bool    g_marketChange = false;

//--- Active Order Block logic state (Pine single active OB) --------
double  g_activeTop        = 0.0;
double  g_activeBot        = 0.0;
bool    g_activeTopValid   = false; // not na(active_top)
bool    g_activeBotValid   = false; // not na(active_bot)
double  g_activeBuyRatio   = 0.0;
bool    g_activeBuyValid   = false; // active_buy_ratio not na
int     g_activeObTrend    = 0;
int     g_activeIndex      = -1;    // index in g_obs of the active OB

//--- Previous-bar snapshots for ta.crossover / ta.crossunder ------
double  g_prevActiveTop      = 0.0;
double  g_prevActiveBot      = 0.0;
bool    g_prevActiveTopValid = false;
bool    g_prevActiveBotValid = false;

//--- Retest signals computed on the processed bar -----------------
bool    g_buyRetest  = false;
bool    g_sellRetest = false;

//--- Order Block collection ---------------------------------------
OrderBlock g_obs[];

//--- Trend line / cloud drawing buffers (recent window) -----------
#define  DRAW_WINDOW 1500
datetime g_trTime[];
double   g_trStop[];
int      g_trDir[];
double   g_trClose[];

//--- Retest event times (for historical crosses) ------------------
datetime g_buyRetTime[];
datetime g_sellRetTime[];

//--- New-bar detection --------------------------------------------
datetime g_lastBarTime = 0;

//--- Object name prefixes -----------------------------------------
#define  OBJ_PFX "VTOBE_"      // matches everything (deinit cleanup)
#define  G_PFX   "VTOBE_G_"    // chart graphics
#define  D_PFX   "VTOBE_D_"    // dashboard

//--- Point / digits helpers ---------------------------------------
double   g_point  = 0.0;
int      g_digits = 0;

//==================================================================//
//                     FORWARD DECLARATIONS                         //
//==================================================================//
void   BuildHistory();
void   ProcessBar(const int shift);
double SeriesH(const int sh);
double SeriesL(const int sh);
double SeriesO(const int sh);
double SeriesC(const int sh);
double SeriesV(const int sh);
datetime SeriesT(const int sh);
double CalcCustomAtr(const int shift,bool &valid);
bool   IsPivotLow(const int shift);
bool   IsPivotHigh(const int shift);
double WindowVolumeRatio(const int shift,const int lookback_len);
bool   IsOverlapping(const double new_top,const double new_bot);
void   PushTrendPoint(const datetime t,const double stop,const int dir,const double c);
void   CheckEntries();
void   ManageTrades();
void   DrawObjects();
void   UpdateDashboard();
int    CountLiveOB(const bool bullish);
int    StrongestOB(const bool bullish);
bool   IsTradingTime();
double NormalizeLots(double lots);
double ComputeLots(const double sl_distance_price);

//==================================================================//
//                          LIFECYCLE                               //
//==================================================================//
int OnInit()
  {
   g_point  = SymbolInfoDouble(_Symbol,SYMBOL_POINT);
   g_digits = (int)SymbolInfoInteger(_Symbol,SYMBOL_DIGITS);

   g_trade.SetExpertMagicNumber((ulong)InpMagic);
   g_trade.SetDeviationInPoints((ulong)InpSlippage);
   g_trade.SetTypeFillingBySymbol(_Symbol);
   g_trade.SetMarginMode();

   ArrayResize(g_obs,0);
   ArrayResize(g_trTime,0);
   ArrayResize(g_trStop,0);
   ArrayResize(g_trDir,0);
   ArrayResize(g_trClose,0);

   BuildHistory();

   g_lastBarTime = SeriesT(0);

   DrawObjects();
   if(InpUseDashboard)
      UpdateDashboard();

   return(INIT_SUCCEEDED);
  }

//------------------------------------------------------------------//
void OnDeinit(const int reason)
  {
   ObjectsDeleteAll(0,OBJ_PFX);
   ChartRedraw(0);
  }

//------------------------------------------------------------------//
void OnTick()
  {
   //--- work on new (closed) bars only for the indicator core -----
   datetime curBarTime = SeriesT(0);
   bool newBar = (curBarTime != g_lastBarTime);

   if(newBar)
     {
      g_lastBarTime = curBarTime;

      //--- the bar that just closed is at shift 1 ------------------
      ProcessBar(1);

      //--- trade decisions are taken on the freshly closed bar -----
      CheckEntries();

      DrawObjects();
     }

   //--- trade management runs on every tick (trailing/BE/partial) --
   ManageTrades();

   if(InpUseDashboard)
      UpdateDashboard();
  }

//==================================================================//
//                     SERIES ACCESS HELPERS                        //
//   Map Pine "source[i]" (0 = current bar) to MQL5 shifts.         //
//==================================================================//
double SeriesH(const int sh){ return iHigh(_Symbol,_Period,sh); }
double SeriesL(const int sh){ return iLow(_Symbol,_Period,sh); }
double SeriesO(const int sh){ return iOpen(_Symbol,_Period,sh); }
double SeriesC(const int sh){ return iClose(_Symbol,_Period,sh); }
double SeriesV(const int sh){ return (double)iVolume(_Symbol,_Period,sh); }
datetime SeriesT(const int sh){ return iTime(_Symbol,_Period,sh); }

//==================================================================//
//                    HISTORY (WARM-UP) BUILDER                     //
//   Replays every available bar oldest -> newest to reproduce the  |
//   exact persistent state Pine would have at the current bar.     //
//==================================================================//
void BuildHistory()
  {
   int bars = iBars(_Symbol,_Period);
   if(bars < InpStLen + InpPivotLen*2 + 5)
      return;

   //--- reset persistent state (fresh Pine run) -------------------
   g_prevLowerBand   = 0.0;
   g_prevUpperBand   = 0.0;
   g_prevTrendStop   = 0.0;
   g_prevAtrValid    = false;
   g_prevMarketTrend = 0;

   g_activeTop        = 0.0;   g_activeBot        = 0.0;
   g_activeTopValid   = false; g_activeBotValid   = false;
   g_activeBuyRatio   = 0.0;   g_activeBuyValid   = false;
   g_activeObTrend    = 0;     g_activeIndex      = -1;

   g_prevActiveTop = 0.0; g_prevActiveBot = 0.0;
   g_prevActiveTopValid = false; g_prevActiveBotValid = false;

   ArrayResize(g_obs,0);
   ArrayResize(g_trTime,0);
   ArrayResize(g_trStop,0);
   ArrayResize(g_trDir,0);
   ArrayResize(g_trClose,0);

   //--- process from the oldest usable bar down to the last closed --
   //    We leave enough right-room so pivots can be confirmed.
   //    History is capped to keep OnInit fast; the Supertrend/OB    |
   //    state converges long before this window is exhausted.       |
   int maxHistory = 20000;
   int firstShift = MathMin(bars - 1, maxHistory);   // oldest processed
   for(int sh = firstShift; sh >= 1; sh--)
      ProcessBar(sh);
  }

//==================================================================//
//              CUSTOM ATR  =  ta.sma(high - low, st_len)           //
//==================================================================//
double CalcCustomAtr(const int shift,bool &valid)
  {
   int bars = iBars(_Symbol,_Period);
   //--- ta.sma needs st_len samples up to (and incl.) current bar --
   if(shift + InpStLen - 1 > bars - 1)
     {
      valid = false;
      return(0.0);
     }
   double sum = 0.0;
   for(int i = 0; i < InpStLen; i++)
      sum += (SeriesH(shift + i) - SeriesL(shift + i));
   valid = true;
   return(sum / (double)InpStLen);
  }

//==================================================================//
//        ta.pivotlow(low, pivot_len, pivot_len) reproduction       //
//   Candidate = low[shift+pivot_len]. Strictly lower than the      |
//   pivot_len bars on BOTH sides -> pivot confirmed on this bar.   |
//==================================================================//
bool IsPivotLow(const int shift)
  {
   int bars = iBars(_Symbol,_Period);
   int c = shift + InpPivotLen;               // candidate offset
   if(c + InpPivotLen > bars - 1)             // need left neighbours
      return(false);
   double v = SeriesL(c);
   for(int i = 1; i <= InpPivotLen; i++)
     {
      if(SeriesL(c + i) <= v) return(false);  // older (left) side
      if(SeriesL(c - i) <= v) return(false);  // newer (right) side
     }
   return(true);
  }

//==================================================================//
//        ta.pivothigh(high, pivot_len, pivot_len) reproduction     //
//==================================================================//
bool IsPivotHigh(const int shift)
  {
   int bars = iBars(_Symbol,_Period);
   int c = shift + InpPivotLen;
   if(c + InpPivotLen > bars - 1)
      return(false);
   double v = SeriesH(c);
   for(int i = 1; i <= InpPivotLen; i++)
     {
      if(SeriesH(c + i) >= v) return(false);
      if(SeriesH(c - i) >= v) return(false);
     }
   return(true);
  }

//==================================================================//
//                 get_window_volume_ratio()                        //
//   Loops i = 0..lookback (inclusive) exactly like Pine.           |
//==================================================================//
double WindowVolumeRatio(const int shift,const int lookback_len)
  {
   double buy_vol  = 0.0;
   double sell_vol = 0.0;
   for(int i = 0; i <= lookback_len; i++)
     {
      if(SeriesC(shift + i) >= SeriesO(shift + i))
         buy_vol  += SeriesV(shift + i);
      else
         sell_vol += SeriesV(shift + i);
     }
   double total_vol = buy_vol + sell_vol;
   double buy_pct   = total_vol > 0.0 ? buy_vol / total_vol : 0.5;
   return(buy_pct);
  }

//==================================================================//
//                    is_overlapping()                              //
//==================================================================//
bool IsOverlapping(const double new_top,const double new_bot)
  {
   if(!g_activeTopValid || !g_activeBotValid)
      return(false);
   return(!(new_bot > g_activeTop || new_top < g_activeBot));
  }

//==================================================================//
//              Trend line / cloud rolling buffer                   //
//==================================================================//
void PushTrendPoint(const datetime t,const double stop,const int dir,const double c)
  {
   int n = ArraySize(g_trTime);
   ArrayResize(g_trTime, n + 1);
   ArrayResize(g_trStop, n + 1);
   ArrayResize(g_trDir,  n + 1);
   ArrayResize(g_trClose,n + 1);
   g_trTime[n]  = t;
   g_trStop[n]  = stop;
   g_trDir[n]   = dir;
   g_trClose[n] = c;

   //--- keep only the most recent DRAW_WINDOW points --------------
   if(n + 1 > DRAW_WINDOW)
     {
      int drop = (n + 1) - DRAW_WINDOW;
      ArrayRemove(g_trTime, 0, drop);
      ArrayRemove(g_trStop, 0, drop);
      ArrayRemove(g_trDir,  0, drop);
      ArrayRemove(g_trClose,0, drop);
     }
  }

//==================================================================//
//                          ProcessBar                              //
//   Reproduces one bar of the Pine script for the bar at `shift`   |
//   (shift 0 = still-forming bar, 1 = last closed bar).            |
//==================================================================//
void ProcessBar(const int shift)
  {
   //=============== CALCULATIONS (Custom Supertrend) ==============//
   bool   atr_valid;
   double custom_atr = CalcCustomAtr(shift, atr_valid);

   double src        = (SeriesH(shift) + SeriesL(shift)) / 2.0;   // hl2
   double close1     = (shift + 1 <= iBars(_Symbol,_Period) - 1) ? SeriesC(shift + 1) : 0.0;

   double upper_band;
   double lower_band;

   if(atr_valid)
     {
      double upper_raw = src + InpStMult * custom_atr;
      double lower_raw = src - InpStMult * custom_atr;

      double prevLowerBand = g_prevLowerBand;   // nz(lower_band[1])
      double prevUpperBand = g_prevUpperBand;   // nz(upper_band[1])

      lower_band = (lower_raw > prevLowerBand || close1 < prevLowerBand) ? lower_raw : prevLowerBand;
      upper_band = (upper_raw < prevUpperBand || close1 > prevUpperBand) ? upper_raw : prevUpperBand;
     }
   else
     {
      //--- atr is na -> bands propagate previous (nz) values -------
      lower_band = g_prevLowerBand;
      upper_band = g_prevUpperBand;
     }

   //--- trend / trend_stop --------------------------------------
   int market_trend;
   if(!g_prevAtrValid)                                   // na(custom_atr[1])
      market_trend = 1;
   else if(g_prevTrendStop == g_prevUpperBand)           // was on upper band
      market_trend = (SeriesC(shift) > upper_band) ? 1 : -1;
   else
      market_trend = (SeriesC(shift) < lower_band) ? -1 : 1;

   double trend_stop = (market_trend == 1) ? lower_band : upper_band;

   //--- marketChange = market_trend != market_trend[1] ----------
   bool marketChange = (market_trend != g_prevMarketTrend);

   //=============== PIVOT DETECTION ==============================//
   bool pivot_low  = IsPivotLow(shift);
   bool pivot_high = IsPivotHigh(shift);

   datetime p_time = SeriesT(shift + InpPivotLen);       // p_idx bar time

   //=============== 1. UPTREND ORDER BLOCKS =====================//
   if(market_trend == 1 && pivot_low)
     {
      double ob_top = MathMin(SeriesO(shift + InpPivotLen), SeriesC(shift + InpPivotLen));
      double ob_bot = ob_top - custom_atr;

      if(!IsOverlapping(ob_top, ob_bot))
        {
         //--- close the previous active OB at p_idx ---------------
         if(g_activeIndex >= 0)
            g_obs[g_activeIndex].EndTime = p_time;

         double buy_ratio  = WindowVolumeRatio(shift, InpPivotLen);
         double sell_ratio = 1.0 - buy_ratio;
         double split      = ob_bot + (ob_top - ob_bot) * buy_ratio;

         OrderBlock ob;
         ob.Top      = ob_top;
         ob.Bottom   = ob_bot;
         ob.Split    = split;
         ob.BuyRatio = buy_ratio;
         ob.SellRatio= sell_ratio;
         ob.Time     = p_time;
         ob.EndTime  = SeriesT(shift);
         ob.Bullish  = true;
         ob.Broken   = false;
         ob.Retested = false;
         ob.Active   = true;
         ob.Live     = true;

         if(g_activeIndex >= 0)
            g_obs[g_activeIndex].Active = false;

         int n = ArraySize(g_obs);
         ArrayResize(g_obs, n + 1);
         g_obs[n] = ob;

         g_activeIndex    = n;
         g_activeTop      = ob_top;    g_activeTopValid = true;
         g_activeBot      = ob_bot;    g_activeBotValid = true;
         g_activeObTrend  = 1;
         g_activeBuyRatio = buy_ratio; g_activeBuyValid = true;
        }
     }

   //=============== 2. DOWNTREND ORDER BLOCKS ===================//
   if(market_trend == -1 && pivot_high)
     {
      double ob_bot = MathMax(SeriesO(shift + InpPivotLen), SeriesC(shift + InpPivotLen));
      double ob_top = ob_bot + custom_atr;

      if(!IsOverlapping(ob_top, ob_bot))
        {
         if(g_activeIndex >= 0)
            g_obs[g_activeIndex].EndTime = p_time;

         double buy_ratio  = WindowVolumeRatio(shift, InpPivotLen);
         double sell_ratio = 1.0 - buy_ratio;
         double split      = ob_bot + (ob_top - ob_bot) * buy_ratio;

         OrderBlock ob;
         ob.Top      = ob_top;
         ob.Bottom   = ob_bot;
         ob.Split    = split;
         ob.BuyRatio = buy_ratio;
         ob.SellRatio= sell_ratio;
         ob.Time     = p_time;
         ob.EndTime  = SeriesT(shift);
         ob.Bullish  = false;
         ob.Broken   = false;
         ob.Retested = false;
         ob.Active   = true;
         ob.Live     = true;

         if(g_activeIndex >= 0)
            g_obs[g_activeIndex].Active = false;

         int n = ArraySize(g_obs);
         ArrayResize(g_obs, n + 1);
         g_obs[n] = ob;

         g_activeIndex    = n;
         g_activeTop      = ob_top;    g_activeTopValid = true;
         g_activeBot      = ob_bot;    g_activeBotValid = true;
         g_activeObTrend  = -1;
         g_activeBuyRatio = buy_ratio; g_activeBuyValid = true;
        }
     }

   //=============== DELETE ON COMPLETE BREAK ====================//
   if(InpDeleteOnBreak && g_activeTopValid && g_activeBotValid)
     {
      bool is_broken = (g_activeObTrend == 1  && SeriesH(shift) < g_activeBot) ||
                       (g_activeObTrend == -1 && SeriesL(shift) > g_activeTop);
      if(is_broken)
        {
         if(g_activeIndex >= 0)
           {
            g_obs[g_activeIndex].Broken = true;
            g_obs[g_activeIndex].Active = false;
            g_obs[g_activeIndex].Live   = false;
           }
         g_activeTop      = 0.0;  g_activeTopValid = false;
         g_activeBot      = 0.0;  g_activeBotValid = false;
         g_activeObTrend  = 0;
         g_activeIndex    = -1;
        }
     }

   //--- Real-time right extension of the active OB --------------
   if(g_activeIndex >= 0)
      g_obs[g_activeIndex].EndTime = SeriesT(shift);

   //=============== RETEST SIGNALS ==============================//
   double active_sell_ratio = 1.0 - g_activeBuyRatio;
   double bull_threshold    = InpBullVolPct / 100.0;
   double bear_threshold    = InpBearVolPct / 100.0;

   bool buy_retest  = false;
   bool sell_retest = false;

   //--- ta.crossover(low, active_top): a>b && a[1]<=b[1] --------
   if(InpShowBullRetest && !pivot_low && g_activeTopValid && g_prevActiveTopValid && !marketChange)
     {
      double a0 = SeriesL(shift);
      double a1 = SeriesL(shift + 1);
      bool   cross = (a0 > g_activeTop) && (a1 <= g_prevActiveTop);
      if(cross && g_activeBuyValid && (g_activeBuyRatio >= bull_threshold))
         buy_retest = true;
     }

   //--- ta.crossunder(high, active_bot): a<b && a[1]>=b[1] ------
   if(InpShowBearRetest && !pivot_high && g_activeBotValid && g_prevActiveBotValid && !marketChange)
     {
      double a0 = SeriesH(shift);
      double a1 = SeriesH(shift + 1);
      bool   cross = (a0 < g_activeBot) && (a1 >= g_prevActiveBot);
      if(cross && g_activeBuyValid && (active_sell_ratio >= bear_threshold))
         sell_retest = true;
     }

   if(buy_retest && g_activeIndex >= 0)
      g_obs[g_activeIndex].Retested = true;
   if(sell_retest && g_activeIndex >= 0)
      g_obs[g_activeIndex].Retested = true;

   //--- record retest event times for historical drawing ---------
   if(buy_retest)
     {
      int nb = ArraySize(g_buyRetTime);
      ArrayResize(g_buyRetTime, nb + 1);
      g_buyRetTime[nb] = SeriesT(shift);
      if(nb + 1 > DRAW_WINDOW) ArrayRemove(g_buyRetTime, 0, (nb + 1) - DRAW_WINDOW);
     }
   if(sell_retest)
     {
      int ns = ArraySize(g_sellRetTime);
      ArrayResize(g_sellRetTime, ns + 1);
      g_sellRetTime[ns] = SeriesT(shift);
      if(ns + 1 > DRAW_WINDOW) ArrayRemove(g_sellRetTime, 0, (ns + 1) - DRAW_WINDOW);
     }

   //=============== EXTRA: pool break-tracking ==================//
   //   Not part of the indicator signal path. Keeps the "Live"    |
   //   flag of superseded (non-active) OBs up to date so the      |
   //   EA can pick the strongest still-valid OB for execution.    |
   for(int k = 0; k < ArraySize(g_obs); k++)
     {
      if(!g_obs[k].Live || g_obs[k].Active)
         continue;
      bool poolBroken = (g_obs[k].Bullish  && SeriesH(shift) < g_obs[k].Bottom) ||
                        (!g_obs[k].Bullish && SeriesL(shift) > g_obs[k].Top);
      if(poolBroken)
         g_obs[k].Live = false;
     }

   //=============== PUBLISH CURRENT-BAR STATE ===================//
   g_customAtr    = custom_atr;
   g_atrValid     = atr_valid;
   g_upperBand    = upper_band;
   g_lowerBand    = lower_band;
   g_marketTrend  = market_trend;
   g_trendStop    = trend_stop;
   g_marketChange = marketChange;
   g_buyRetest    = buy_retest;
   g_sellRetest   = sell_retest;

   //--- store trend line point (plot.style_linebr: gap on change) -
   PushTrendPoint(SeriesT(shift), trend_stop, market_trend, SeriesC(shift));

   //=============== SNAPSHOT FOR NEXT BAR (series [1]) ===========//
   g_prevLowerBand      = lower_band;
   g_prevUpperBand      = upper_band;
   g_prevTrendStop      = trend_stop;
   g_prevAtrValid       = atr_valid;
   g_prevMarketTrend    = market_trend;
   g_prevActiveTop      = g_activeTop;
   g_prevActiveBot      = g_activeBot;
   g_prevActiveTopValid = g_activeTopValid;
   g_prevActiveBotValid = g_activeBotValid;
  }

//==================================================================//
//                        OB POOL HELPERS                           //
//==================================================================//
int CountLiveOB(const bool bullish)
  {
   int cnt = 0;
   for(int i = 0; i < ArraySize(g_obs); i++)
      if(g_obs[i].Live && g_obs[i].Bullish == bullish)
         cnt++;
   return(cnt);
  }

//--- index of strongest still-live OB (highest buy%/sell%) --------
int StrongestOB(const bool bullish)
  {
   int    best = -1;
   double bestScore = -1.0;
   for(int i = 0; i < ArraySize(g_obs); i++)
     {
      if(!g_obs[i].Live || g_obs[i].Bullish != bullish)
         continue;
      double score = bullish ? g_obs[i].BuyRatio : g_obs[i].SellRatio;
      if(score > bestScore)
        {
         bestScore = score;
         best      = i;
        }
     }
   return(best);
  }

//==================================================================//
//                        LAST SWING HELPERS                        //
//   Most recent confirmed pivot low/high price (for dynamic SL).   |
//==================================================================//
double LastSwingLow(const int maxBars)
  {
   for(int sh = 1; sh <= maxBars; sh++)
      if(IsPivotLow(sh))
         return(SeriesL(sh + InpPivotLen));
   return(0.0);
  }

double LastSwingHigh(const int maxBars)
  {
   for(int sh = 1; sh <= maxBars; sh++)
      if(IsPivotHigh(sh))
         return(SeriesH(sh + InpPivotLen));
   return(0.0);
  }

//==================================================================//
//                         TRADING TIME                             //
//==================================================================//
bool IsTradingTime()
  {
   if(!InpUseTradingHours)
      return(true);
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   int h = dt.hour;
   if(InpStartHour <= InpEndHour)
      return(h >= InpStartHour && h < InpEndHour);
   //--- wrap-around window (e.g. 22 -> 06) ------------------------
   return(h >= InpStartHour || h < InpEndHour);
  }

//==================================================================//
//                      POSITION COUNTING                           //
//==================================================================//
int CountPositions(const int type)  // type: -1 any, else POSITION_TYPE_*
  {
   int cnt = 0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((long)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      if(type == -1 || (int)PositionGetInteger(POSITION_TYPE) == type)
         cnt++;
     }
   return(cnt);
  }

//==================================================================//
//                       LOT CALCULATION                            //
//==================================================================//
double NormalizeLots(double lots)
  {
   double minLot  = SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN);
   double maxLot  = SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MAX);
   double lotStep = SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP);
   if(lotStep <= 0.0) lotStep = 0.01;
   lots = MathFloor(lots / lotStep + 1e-9) * lotStep;
   if(lots < minLot) lots = minLot;
   if(lots > maxLot) lots = maxLot;
   return(lots);
  }

double ComputeLots(const double sl_distance_price)
  {
   if(InpRiskMode == RISK_FIXED_LOTS)
      return(NormalizeLots(InpFixedLot));

   if(sl_distance_price <= 0.0)
      return(NormalizeLots(InpFixedLot));

   double tickValue = SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_VALUE);
   double tickSize  = SymbolInfoDouble(_Symbol,SYMBOL_TRADE_TICK_SIZE);
   if(tickValue <= 0.0 || tickSize <= 0.0)
      return(NormalizeLots(InpFixedLot));

   double balance    = AccountInfoDouble(ACCOUNT_BALANCE);
   double riskAmount = balance * InpRiskPercent / 100.0;
   double ticks      = sl_distance_price / tickSize;
   double lossPerLot = ticks * tickValue;
   if(lossPerLot <= 0.0)
      return(NormalizeLots(InpFixedLot));

   double lots = riskAmount / lossPerLot;
   return(NormalizeLots(lots));
  }

//==================================================================//
//                          CHECK ENTRIES                           //
//   The indicator produced the signal; the EA only executes.       |
//==================================================================//
void CheckEntries()
  {
   //--- global gates ---------------------------------------------
   if(!IsTradingTime())
      return;
   if(InpUseNewsFilter)
     {
      //--- optional placeholder: no calendar dependency added.     |
      //    Left as a hook so no external data/DLL is required.     |
     }

   double spread = (double)SymbolInfoInteger(_Symbol,SYMBOL_SPREAD);
   if(spread > InpMaxSpread)
      return;

   if(CountPositions(-1) >= InpMaxOpenTrades)
      return;

   double ask = SymbolInfoDouble(_Symbol,SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol,SYMBOL_BID);

   //================== BUY ==================//
   bool buyAllowed = (InpDirection == TRADE_BUY_ONLY || InpDirection == TRADE_BUY_SELL);
   if(buyAllowed &&
      g_buyRetest &&                         // indicator bullish retest
      g_marketTrend == 1 &&                  // trend bullish
      g_activeObTrend == 1 &&                // active OB bullish
      CountPositions(POSITION_TYPE_BUY) == 0)
     {
      int obIdx = StrongestOB(true);         // pick strongest bullish OB
      double entry = ask;

      //--- dynamic SL priority: Supertrend -> OB bottom -> swing --
      double sl = 0.0;
      double atrBuf = g_customAtr * InpAtrSLBuffer;

      if(InpUseDynamicSL)
        {
         if(g_trendStop < entry && g_trendStop > 0.0)
            sl = g_trendStop;                                   // 1. Supertrend
         else if(obIdx >= 0 && g_obs[obIdx].Bottom < entry)
            sl = g_obs[obIdx].Bottom;                           // 2. OB bottom
         else
           {
            double sw = LastSwingLow(300);
            if(sw > 0.0 && sw < entry)
               sl = sw;                                         // 3. Swing low
            else
               sl = entry - atrBuf;                             // 4. ATR buffer
           }
        }
      else
         sl = entry - atrBuf;

      double slDist = entry - sl;
      if(slDist <= 0.0) slDist = atrBuf;
      double minStop = (double)SymbolInfoInteger(_Symbol,SYMBOL_TRADE_STOPS_LEVEL) * g_point;
      if(slDist < minStop) slDist = minStop;
      sl = entry - slDist;

      double tp = 0.0;                                          // trend-following: no fixed TP
      if(InpUseDynamicTP)
         tp = entry + slDist * InpDynamicTP_R;

      double lots = ComputeLots(slDist);

      g_trade.SetDeviationInPoints((ulong)InpSlippage);
      if(g_trade.Buy(lots, _Symbol, 0.0,
                     NormalizeDouble(sl, g_digits),
                     tp > 0.0 ? NormalizeDouble(tp, g_digits) : 0.0,
                     "VTOBE Buy"))
        {
         if(obIdx >= 0) g_obs[obIdx].Retested = true;
        }
     }

   //================== SELL ==================//
   bool sellAllowed = (InpDirection == TRADE_SELL_ONLY || InpDirection == TRADE_BUY_SELL);
   if(sellAllowed &&
      g_sellRetest &&                        // indicator bearish retest
      g_marketTrend == -1 &&                 // trend bearish
      g_activeObTrend == -1 &&               // active OB bearish
      CountPositions(POSITION_TYPE_SELL) == 0)
     {
      int obIdx = StrongestOB(false);
      double entry = bid;

      double sl = 0.0;
      double atrBuf = g_customAtr * InpAtrSLBuffer;

      if(InpUseDynamicSL)
        {
         if(g_trendStop > entry)
            sl = g_trendStop;                                   // 1. Supertrend
         else if(obIdx >= 0 && g_obs[obIdx].Top > entry)
            sl = g_obs[obIdx].Top;                              // 2. OB top
         else
           {
            double sw = LastSwingHigh(300);
            if(sw > entry)
               sl = sw;                                         // 3. Swing high
            else
               sl = entry + atrBuf;                             // 4. ATR buffer
           }
        }
      else
         sl = entry + atrBuf;

      double slDist = sl - entry;
      if(slDist <= 0.0) slDist = atrBuf;
      double minStop = (double)SymbolInfoInteger(_Symbol,SYMBOL_TRADE_STOPS_LEVEL) * g_point;
      if(slDist < minStop) slDist = minStop;
      sl = entry + slDist;

      double tp = 0.0;
      if(InpUseDynamicTP)
         tp = entry - slDist * InpDynamicTP_R;

      double lots = ComputeLots(slDist);

      g_trade.SetDeviationInPoints((ulong)InpSlippage);
      if(g_trade.Sell(lots, _Symbol, 0.0,
                      NormalizeDouble(sl, g_digits),
                      tp > 0.0 ? NormalizeDouble(tp, g_digits) : 0.0,
                      "VTOBE Sell"))
        {
         if(obIdx >= 0) g_obs[obIdx].Retested = true;
        }
     }
  }

//==================================================================//
//                  PER-POSITION REGISTRY (R tracking)              //
//==================================================================//
ulong  g_regTicket[];
double g_regRisk[];     // initial risk in price units (1R)
bool   g_regBE[];       // break-even already applied
bool   g_regPartial[];  // partial TP already taken

int RegFind(const ulong ticket)
  {
   for(int i = 0; i < ArraySize(g_regTicket); i++)
      if(g_regTicket[i] == ticket)
         return(i);
   return(-1);
  }

int RegAdd(const ulong ticket,const double risk)
  {
   int n = ArraySize(g_regTicket);
   ArrayResize(g_regTicket, n + 1);
   ArrayResize(g_regRisk,   n + 1);
   ArrayResize(g_regBE,     n + 1);
   ArrayResize(g_regPartial,n + 1);
   g_regTicket[n]  = ticket;
   g_regRisk[n]    = risk;
   g_regBE[n]      = false;
   g_regPartial[n] = false;
   return(n);
  }

//--- drop registry rows whose position no longer exists -----------
void RegPrune()
  {
   for(int i = ArraySize(g_regTicket) - 1; i >= 0; i--)
     {
      if(!PositionSelectByTicket(g_regTicket[i]))
        {
         ArrayRemove(g_regTicket,i,1);
         ArrayRemove(g_regRisk,  i,1);
         ArrayRemove(g_regBE,    i,1);
         ArrayRemove(g_regPartial,i,1);
        }
     }
  }

//==================================================================//
//                          MANAGE TRADES                           //
//   Trend-following exits + Supertrend trailing + BE + partial TP. |
//==================================================================//
void ManageTrades()
  {
   RegPrune();

   double bid = SymbolInfoDouble(_Symbol,SYMBOL_BID);
   double ask = SymbolInfoDouble(_Symbol,SYMBOL_ASK);
   double buf = InpCommissionBuffer * g_point;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((long)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;

      int    type  = (int)PositionGetInteger(POSITION_TYPE);
      double open  = PositionGetDouble(POSITION_PRICE_OPEN);
      double curSL = PositionGetDouble(POSITION_SL);
      double curTP = PositionGetDouble(POSITION_TP);
      double vol   = PositionGetDouble(POSITION_VOLUME);

      //--- register on first sight (capture 1R) -------------------
      int r = RegFind(ticket);
      if(r < 0)
        {
         double risk;
         if(curSL > 0.0)
            risk = MathAbs(open - curSL);
         else
            risk = g_customAtr * InpAtrSLBuffer;
         if(risk <= 0.0) risk = g_customAtr * InpAtrSLBuffer;
         r = RegAdd(ticket, risk);
        }
      double R = g_regRisk[r];

      //=========== 1. TREND REVERSAL EXIT (trend following) =======//
      if(type == POSITION_TYPE_BUY && g_marketTrend == -1)
        {
         g_trade.PositionClose(ticket);
         continue;
        }
      if(type == POSITION_TYPE_SELL && g_marketTrend == 1)
        {
         g_trade.PositionClose(ticket);
         continue;
        }

      //=========== 2. PARTIAL TAKE PROFIT =========================//
      if(InpUsePartialTP && !g_regPartial[r] && R > 0.0)
        {
         double profitPrice = (type == POSITION_TYPE_BUY) ? (bid - open) : (open - ask);
         if(profitPrice >= InpPartialR * R)
           {
            double closeVol = NormalizeLots(vol * InpPartialPct / 100.0);
            if(closeVol > 0.0 && closeVol < vol)
              {
               if(g_trade.PositionClosePartial(ticket, closeVol))
                  g_regPartial[r] = true;
              }
           }
        }

      //=========== 3. BREAK EVEN ==================================//
      if(InpUseBreakEven && !g_regBE[r] && R > 0.0)
        {
         double profitPrice = (type == POSITION_TYPE_BUY) ? (bid - open) : (open - ask);
         if(profitPrice >= InpBreakEvenR * R)
           {
            double beSL = (type == POSITION_TYPE_BUY) ? (open + buf) : (open - buf);
            bool doMove = (type == POSITION_TYPE_BUY)  ? (beSL > curSL || curSL == 0.0)
                                                       : (beSL < curSL || curSL == 0.0);
            if(doMove)
              {
               if(g_trade.PositionModify(ticket, NormalizeDouble(beSL,g_digits), curTP))
                  g_regBE[r] = true;
               curSL = beSL;
              }
           }
        }

      //=========== 4. SUPERTREND TRAILING STOP ====================//
      if(InpUseTrailing && g_atrValid)
        {
         double newSL = g_trendStop;
         if(type == POSITION_TYPE_BUY)
           {
            //--- only ratchet up, never below the market ----------
            if(newSL < bid && (newSL > curSL || curSL == 0.0))
               g_trade.PositionModify(ticket, NormalizeDouble(newSL,g_digits), curTP);
           }
         else // SELL
           {
            if(newSL > ask && (newSL < curSL || curSL == 0.0))
               g_trade.PositionModify(ticket, NormalizeDouble(newSL,g_digits), curTP);
           }
        }
     }
  }

//==================================================================//
//                        DRAWING HELPERS                           //
//==================================================================//

//--- emulate TradingView color.new(col, transp) over the chart bg -
color ColorBlend(const color c,const double keep)
  {
   uint cu = (uint)c;
   uint bg = (uint)ChartGetInteger(0,CHART_COLOR_BACKGROUND);
   int r1 = (int)(cu & 0xFF), g1 = (int)((cu >> 8) & 0xFF), b1 = (int)((cu >> 16) & 0xFF);
   int r2 = (int)(bg & 0xFF), g2 = (int)((bg >> 8) & 0xFF), b2 = (int)((bg >> 16) & 0xFF);
   double k = keep; if(k < 0.0) k = 0.0; if(k > 1.0) k = 1.0;
   int r = (int)(r1 * k + r2 * (1.0 - k));
   int g = (int)(g1 * k + g2 * (1.0 - k));
   int b = (int)(b1 * k + b2 * (1.0 - k));
   return((color)(r | (g << 8) | (b << 16)));
  }

//--- keep factor from a Pine transparency value (0..100) ----------
double KeepFromTransp(const double transp){ return(1.0 - transp / 100.0); }

//--- filled rectangle --------------------------------------------
void MakeRect(const string name,const datetime t1,const double p1,
              const datetime t2,const double p2,const color col,const bool fill)
  {
   if(ObjectFind(0,name) < 0)
      ObjectCreate(0,name,OBJ_RECTANGLE,0,t1,p1,t2,p2);
   ObjectSetInteger(0,name,OBJPROP_TIME,0,t1);
   ObjectSetDouble (0,name,OBJPROP_PRICE,0,p1);
   ObjectSetInteger(0,name,OBJPROP_TIME,1,t2);
   ObjectSetDouble (0,name,OBJPROP_PRICE,1,p2);
   ObjectSetInteger(0,name,OBJPROP_COLOR,col);
   ObjectSetInteger(0,name,OBJPROP_FILL,fill);
   ObjectSetInteger(0,name,OBJPROP_BACK,true);
   ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false);
   ObjectSetInteger(0,name,OBJPROP_HIDDEN,true);
  }

//--- trend segment (line) ----------------------------------------
void MakeSeg(const string name,const datetime t1,const double p1,
             const datetime t2,const double p2,const color col,const int width)
  {
   if(ObjectFind(0,name) < 0)
      ObjectCreate(0,name,OBJ_TREND,0,t1,p1,t2,p2);
   ObjectSetInteger(0,name,OBJPROP_TIME,0,t1);
   ObjectSetDouble (0,name,OBJPROP_PRICE,0,p1);
   ObjectSetInteger(0,name,OBJPROP_TIME,1,t2);
   ObjectSetDouble (0,name,OBJPROP_PRICE,1,p2);
   ObjectSetInteger(0,name,OBJPROP_COLOR,col);
   ObjectSetInteger(0,name,OBJPROP_WIDTH,width);
   ObjectSetInteger(0,name,OBJPROP_RAY_RIGHT,false);
   ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false);
   ObjectSetInteger(0,name,OBJPROP_HIDDEN,true);
  }

//--- text label at a price/time ----------------------------------
void MakeText(const string name,const datetime t,const double p,
              const string txt,const color col,const int anchor)
  {
   if(ObjectFind(0,name) < 0)
      ObjectCreate(0,name,OBJ_TEXT,0,t,p);
   ObjectSetInteger(0,name,OBJPROP_TIME,0,t);
   ObjectSetDouble (0,name,OBJPROP_PRICE,0,p);
   ObjectSetString (0,name,OBJPROP_TEXT,txt);
   ObjectSetInteger(0,name,OBJPROP_COLOR,col);
   ObjectSetInteger(0,name,OBJPROP_ANCHOR,anchor);
   ObjectSetInteger(0,name,OBJPROP_FONTSIZE,8);
   ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false);
   ObjectSetInteger(0,name,OBJPROP_HIDDEN,true);
  }

//--- arrow (retest cross / entry) --------------------------------
void MakeArrow(const string name,const datetime t,const double p,
               const int code,const color col)
  {
   if(ObjectFind(0,name) < 0)
      ObjectCreate(0,name,OBJ_ARROW,0,t,p);
   ObjectSetInteger(0,name,OBJPROP_TIME,0,t);
   ObjectSetDouble (0,name,OBJPROP_PRICE,0,p);
   ObjectSetInteger(0,name,OBJPROP_ARROWCODE,code);
   ObjectSetInteger(0,name,OBJPROP_COLOR,col);
   ObjectSetInteger(0,name,OBJPROP_WIDTH,1);
   ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false);
   ObjectSetInteger(0,name,OBJPROP_HIDDEN,true);
  }

//==================================================================//
//                          DRAW OBJECTS                            //
//   Re-creates the whole graphic layer (called once per new bar).  |
//==================================================================//
void DrawObjects()
  {
   ObjectsDeleteAll(0, G_PFX);

   int n = ArraySize(g_trTime);
   int drawBars = 400;
   int start = MathMax(0, n - drawBars);

   //=============== TREND CLOUD FILL (optional) ================//
   if(InpShowFill)
     {
      for(int i = start; i < n; i++)
        {
         datetime t1 = g_trTime[i];
         datetime t2 = (i + 1 < n) ? g_trTime[i + 1] : (t1 + PeriodSeconds());
         color cc = (g_trDir[i] == 1) ? ColorBlend(InpCloudBull, KeepFromTransp(80))
                                      : ColorBlend(InpCloudBear, KeepFromTransp(80));
         MakeRect(G_PFX + "cloud_" + (string)i, t1, g_trClose[i], t2, g_trStop[i], cc, true);
        }
     }

   //=============== TREND STOP LINE ============================//
   for(int i = start + 1; i < n; i++)
     {
      //--- plot.style_linebr: break the line on a trend change ----
      if(g_trDir[i] != g_trDir[i - 1])
         continue;
      color lc = (g_trDir[i] == 1) ? InpCloudBull : InpCloudBear;
      MakeSeg(G_PFX + "trend_" + (string)i, g_trTime[i - 1], g_trStop[i - 1],
              g_trTime[i], g_trStop[i], lc, 1);
     }

   //=============== ORDER BLOCKS ===============================//
   int obTotal = ArraySize(g_obs);
   int obStart = MathMax(0, obTotal - 80);       // limit drawn OB count
   for(int i = obStart; i < obTotal; i++)
     {
      if(g_obs[i].Broken)                          // deleted-on-break
         continue;

      color baseCol = g_obs[i].Bullish ? InpBullCol : InpBearCol;
      // TradingView transparencies: 85 (weak) / 75 (strong) per zone
      color topFill, botFill;
      if(g_obs[i].Bullish)
        {
         topFill = ColorBlend(baseCol, KeepFromTransp(85)); // sell zone (upper)
         botFill = ColorBlend(baseCol, KeepFromTransp(75)); // buy zone  (lower)
        }
      else
        {
         topFill = ColorBlend(baseCol, KeepFromTransp(75)); // sell zone (upper)
         botFill = ColorBlend(baseCol, KeepFromTransp(85)); // buy zone  (lower)
        }
      color border = ColorBlend(baseCol, KeepFromTransp(40));

      string tag = (string)i;
      //--- upper zone (split -> top) : filled fill-colour ---------
      MakeRect(G_PFX + "obT_" + tag, g_obs[i].Time, g_obs[i].Top,
               g_obs[i].EndTime, g_obs[i].Split, topFill, true);
      //--- lower zone (bottom -> split) : filled fill-colour ------
      MakeRect(G_PFX + "obB_" + tag, g_obs[i].Time, g_obs[i].Split,
               g_obs[i].EndTime, g_obs[i].Bottom, botFill, true);
      //--- outline (unfilled) reproduces the TradingView border ---
      MakeRect(G_PFX + "obO_" + tag, g_obs[i].Time, g_obs[i].Top,
               g_obs[i].EndTime, g_obs[i].Bottom, border, false);

      //--- Sell % / Buy % labels (right aligned) ------------------
      string topTxt = "Sell: " + (string)(int)MathRound(g_obs[i].SellRatio * 100.0) + "%";
      string botTxt = "Buy: "  + (string)(int)MathRound(g_obs[i].BuyRatio  * 100.0) + "%";
      double topMid = (g_obs[i].Top   + g_obs[i].Split) / 2.0;
      double botMid = (g_obs[i].Split + g_obs[i].Bottom) / 2.0;
      MakeText(G_PFX + "obTt_" + tag, g_obs[i].EndTime, topMid, topTxt, InpTxtCol, ANCHOR_RIGHT);
      MakeText(G_PFX + "obBt_" + tag, g_obs[i].EndTime, botMid, botTxt, InpTxtCol, ANCHOR_RIGHT);
     }

   //=============== RETEST CROSSES =============================//
   datetime firstTime = (n > 0) ? g_trTime[start] : 0;
   for(int i = 0; i < ArraySize(g_buyRetTime); i++)
     {
      if(g_buyRetTime[i] < firstTime) continue;
      double lo = iLow(_Symbol,_Period, iBarShift(_Symbol,_Period,g_buyRetTime[i]));
      MakeArrow(G_PFX + "brt_" + (string)i, g_buyRetTime[i], lo - g_customAtr * 0.15, 251, InpBullSigCol);
     }
   for(int i = 0; i < ArraySize(g_sellRetTime); i++)
     {
      if(g_sellRetTime[i] < firstTime) continue;
      double hi = iHigh(_Symbol,_Period, iBarShift(_Symbol,_Period,g_sellRetTime[i]));
      MakeArrow(G_PFX + "srt_" + (string)i, g_sellRetTime[i], hi + g_customAtr * 0.15, 251, InpBearSigCol);
     }

   //=============== ENTRY / SL / TP FOR OPEN TRADES ============//
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(!PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((long)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;

      int      type = (int)PositionGetInteger(POSITION_TYPE);
      datetime ot   = (datetime)PositionGetInteger(POSITION_TIME);
      double   op   = PositionGetDouble(POSITION_PRICE_OPEN);
      double   sl   = PositionGetDouble(POSITION_SL);
      double   tp   = PositionGetDouble(POSITION_TP);
      datetime now  = SeriesT(0);
      string   tk   = (string)ticket;

      color arrCol = (type == POSITION_TYPE_BUY) ? InpBullSigCol : InpBearSigCol;
      int   arrCode= (type == POSITION_TYPE_BUY) ? 233 : 234; // up / down arrow
      MakeArrow(G_PFX + "ent_" + tk, ot, op, arrCode, arrCol);

      if(sl > 0.0)
        {
         MakeSeg(G_PFX + "sl_" + tk, ot, sl, now, sl, clrTomato, 1);
         MakeText(G_PFX + "slt_" + tk, now, sl, " SL", clrTomato, ANCHOR_LEFT);
        }
      if(tp > 0.0)
        {
         MakeSeg(G_PFX + "tp_" + tk, ot, tp, now, tp, clrLime, 1);
         MakeText(G_PFX + "tpt_" + tk, now, tp, " TP", clrLime, ANCHOR_LEFT);
        }
      string lbl = (type == POSITION_TYPE_BUY ? "BUY " : "SELL ") + DoubleToString(op, g_digits);
      MakeText(G_PFX + "lbl_" + tk, ot, op, lbl, arrCol, ANCHOR_RIGHT);
     }

   ChartRedraw(0);
  }

//==================================================================//
//                          DASHBOARD                               //
//==================================================================//
void DashLabel(const string key,const int row,const string txt,const color col,const int xoff=0)
  {
   string name = D_PFX + "L_" + key;
   if(ObjectFind(0,name) < 0)
      ObjectCreate(0,name,OBJ_LABEL,0,0,0);
   ObjectSetInteger(0,name,OBJPROP_CORNER,CORNER_LEFT_UPPER);
   ObjectSetInteger(0,name,OBJPROP_XDISTANCE,14 + xoff);
   ObjectSetInteger(0,name,OBJPROP_YDISTANCE,26 + row * 16);
   ObjectSetString (0,name,OBJPROP_TEXT,txt);
   ObjectSetInteger(0,name,OBJPROP_COLOR,col);
   ObjectSetInteger(0,name,OBJPROP_FONTSIZE,8);
   ObjectSetString (0,name,OBJPROP_FONT,"Consolas");
   ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false);
   ObjectSetInteger(0,name,OBJPROP_HIDDEN,true);
  }

double FloatingProfit()
  {
   double p = 0.0;
   for(int i = PositionsTotal() - 1; i >= 0; i--)
     {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0 || !PositionSelectByTicket(ticket)) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if((long)PositionGetInteger(POSITION_MAGIC) != InpMagic) continue;
      p += PositionGetDouble(POSITION_PROFIT) + PositionGetDouble(POSITION_SWAP);
     }
   return(p);
  }

double TodaysProfit()
  {
   MqlDateTime dt; TimeToStruct(TimeCurrent(), dt);
   dt.hour = 0; dt.min = 0; dt.sec = 0;
   datetime dayStart = StructToTime(dt);
   if(!HistorySelect(dayStart, TimeCurrent()))
      return(0.0);
   double p = 0.0;
   int deals = HistoryDealsTotal();
   for(int i = 0; i < deals; i++)
     {
      ulong ticket = HistoryDealGetTicket(i);
      if(ticket == 0) continue;
      if(HistoryDealGetString(ticket,DEAL_SYMBOL) != _Symbol) continue;
      if((long)HistoryDealGetInteger(ticket,DEAL_MAGIC) != InpMagic) continue;
      p += HistoryDealGetDouble(ticket,DEAL_PROFIT)
         + HistoryDealGetDouble(ticket,DEAL_SWAP)
         + HistoryDealGetDouble(ticket,DEAL_COMMISSION);
     }
   return(p);
  }

void UpdateDashboard()
  {
   //--- panel background -----------------------------------------
   string panel = D_PFX + "panel";
   if(ObjectFind(0,panel) < 0)
      ObjectCreate(0,panel,OBJ_RECTANGLE_LABEL,0,0,0);
   ObjectSetInteger(0,panel,OBJPROP_CORNER,CORNER_LEFT_UPPER);
   ObjectSetInteger(0,panel,OBJPROP_XDISTANCE,8);
   ObjectSetInteger(0,panel,OBJPROP_YDISTANCE,8);
   ObjectSetInteger(0,panel,OBJPROP_XSIZE,246);
   ObjectSetInteger(0,panel,OBJPROP_YSIZE,290);
   ObjectSetInteger(0,panel,OBJPROP_BGCOLOR,(color)C'18,20,28');
   ObjectSetInteger(0,panel,OBJPROP_BORDER_TYPE,BORDER_FLAT);
   ObjectSetInteger(0,panel,OBJPROP_COLOR,(color)C'60,64,80');
   ObjectSetInteger(0,panel,OBJPROP_BACK,false);
   ObjectSetInteger(0,panel,OBJPROP_SELECTABLE,false);
   ObjectSetInteger(0,panel,OBJPROP_HIDDEN,true);

   //--- gather metrics -------------------------------------------
   string trendTxt = (g_marketTrend == 1) ? "BULLISH" : "BEARISH";
   color  trendCol = (g_marketTrend == 1) ? InpCloudBull : InpCloudBear;
   double strength = (g_customAtr > 0.0)
                     ? MathAbs(SeriesC(1) - g_trendStop) / g_customAtr
                     : 0.0;

   int bullOB = CountLiveOB(true);
   int bearOB = CountLiveOB(false);
   int sBull  = StrongestOB(true);
   int sBear  = StrongestOB(false);
   double bestBuy  = (sBull >= 0) ? g_obs[sBull].BuyRatio  * 100.0 : 0.0;
   double bestSell = (sBear >= 0) ? g_obs[sBear].SellRatio * 100.0 : 0.0;

   int    openTrades = CountPositions(-1);
   double floatP     = FloatingProfit();
   double dayP       = TodaysProfit();
   double spread     = (double)SymbolInfoInteger(_Symbol,SYMBOL_SPREAD);
   string riskTxt    = (InpRiskMode == RISK_PERCENT)
                       ? "Risk " + DoubleToString(InpRiskPercent,2) + "%"
                       : "Fixed " + DoubleToString(InpFixedLot,2) + " lot";
   color  floatCol   = (floatP >= 0.0) ? InpCloudBull : InpCloudBear;
   color  dayCol     = (dayP   >= 0.0) ? InpCloudBull : InpCloudBear;
   color  white      = (color)C'220,224,232';
   color  grey       = (color)C'140,146,160';

   //--- rows ------------------------------------------------------
   int rr = 0;
   DashLabel("title", rr++, "VOLUME-TREND OB ENGINE", white);
   DashLabel("trendk", rr,   "Trend", grey);
   DashLabel("trendv", rr++, trendTxt, trendCol, 120);
   DashLabel("strk",  rr,    "Trend Strength", grey);
   DashLabel("strv",  rr++,  DoubleToString(strength,2), white, 120);
   DashLabel("bobk",  rr,    "Bullish OB", grey);
   DashLabel("bobv",  rr++,  (string)bullOB, InpCloudBull, 120);
   DashLabel("sobk",  rr,    "Bearish OB", grey);
   DashLabel("sobv",  rr++,  (string)bearOB, InpCloudBear, 120);
   DashLabel("bbk",   rr,    "Strongest Buy %", grey);
   DashLabel("bbv",   rr++,  DoubleToString(bestBuy,0) + "%", InpCloudBull, 120);
   DashLabel("bsk",   rr,    "Strongest Sell %", grey);
   DashLabel("bsv",   rr++,  DoubleToString(bestSell,0) + "%", InpCloudBear, 120);
   DashLabel("otk",   rr,    "Open Trades", grey);
   DashLabel("otv",   rr++,  (string)openTrades, white, 120);
   DashLabel("fpk",   rr,    "Floating Profit", grey);
   DashLabel("fpv",   rr++,  DoubleToString(floatP,2), floatCol, 120);
   DashLabel("dpk",   rr,    "Today's Profit", grey);
   DashLabel("dpv",   rr++,  DoubleToString(dayP,2), dayCol, 120);
   DashLabel("rsk",   rr,    "Risk", grey);
   DashLabel("rsv",   rr++,  riskTxt, white, 120);
   DashLabel("spk",   rr,    "Spread", grey);
   DashLabel("spv",   rr++,  DoubleToString(spread,0) + " pts", white, 120);
   DashLabel("mgk",   rr,    "Magic", grey);
   DashLabel("mgv",   rr++,  (string)InpMagic, white, 120);
   DashLabel("tfk",   rr,    "Timeframe", grey);
   DashLabel("tfv",   rr++,  EnumToString((ENUM_TIMEFRAMES)_Period), white, 120);
   DashLabel("syk",   rr,    "Symbol", grey);
   DashLabel("syv",   rr++,  _Symbol, white, 120);
  }
//+------------------------------------------------------------------+

