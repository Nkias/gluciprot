'use strict';
// Produit des cas de référence en faisant tourner le determine-basal d'origine (oref0, licence MIT) sur des entrées
// tirées au hasard (graine fixe). Sortie : les valeurs au point de décision (__dbg), les réglages, et la décision.
// Les messages de diagnostic du code d'origine partent sur la sortie d'erreur, laissée telle quelle.
const determine = require('./db.js');
const tb = require('./bst.js');
let seed = 20261115;
function rnd() { seed = (seed * 1664525 + 1013904223) % 4294967296; return seed / 4294967296; }
function pick(a, b) { return a + (b - a) * rnd(); }
function r(x, d) { const s = Math.pow(10, d || 0); return Math.round(x * s) / s; }
const now = new Date('2026-11-15T12:20:00Z');
const cases = [];
let failures = 0;
for (let n = 0; n < 800; n++) {
  const basal = r(pick(0.4, 2.2), 2);
  const profile = {
    current_basal: basal, max_basal: r(pick(2, 6), 1), max_daily_basal: r(basal * pick(1, 1.6), 2), max_iob: r(pick(3, 12), 1),
    sens: r(pick(15, 60), 0), carb_ratio: r(pick(4, 15), 1), min_bg: 100, max_bg: 100, target_bg: 100, dia: 6,
    max_daily_safety_multiplier: 3, current_basal_safety_multiplier: 4, skip_neutral_temps: rnd() < 0.15,
    enableSMB_always: rnd() < 0.7, enableSMB_with_COB: true, enableSMB_after_carbs: true, enableSMB_with_temptarget: false,
    enableUAM: rnd() < 0.8, allowSMB_with_high_temptarget: false, maxSMBBasalMinutes: 30, maxUAMSMBBasalMinutes: 30,
    SMBInterval: 3, bolus_increment: 0.05, carbsReqThreshold: 1, remainingCarbsCap: 90, maxCOB: 120, min_5m_carbimpact: 8,
    temptargetSet: false, autosens_max: 1.2, autosens_min: 0.7, out_units: 'mg/dL', A52_risk_enable: false,
    exercise_mode: false, half_basal_exercise_target: 160, sensitivity_raises_target: false, resistance_lowers_target: false,
    adv_target_adjustments: false, noisyCGMTargetMultiplier: 1.3, remainingCarbsFraction: 1
  };
  const bg = r(pick(55, 320), 0);
  const delta = r(pick(-12, 14), 1);
  const gs = { glucose: bg, delta: delta, short_avgdelta: r(delta + pick(-3, 3), 2), long_avgdelta: r(delta + pick(-4, 4), 2),
               date: now.getTime() - 60000 * (rnd() < 0.04 ? pick(12.5, 20) : pick(0.5, 4)), noise: 1 };
  if (rnd() < 0.03) { gs.delta = 0; gs.short_avgdelta = r(pick(-0.9, 0.9), 2); gs.long_avgdelta = r(pick(-0.9, 0.9), 2); }
  const micro = rnd() < 0.85;
  const iob0 = r(pick(-1.5, 9), 2), act0 = r(Math.max(-0.01, iob0 * pick(0.004, 0.012)), 4);
  const lastBolusTime = now.getTime() - 60000 * pick(1, 40);
  const hasTemp = rnd() < 0.5;
  const currenttemp = hasTemp ? { duration: r(pick(1, 29), 0), rate: r(pick(0, profile.max_basal), 2), temp: 'absolute' }
                              : { duration: 0, rate: 0, temp: 'absolute' };
  const lastTemp = hasTemp ? { date: now.getTime() - 60000 * (30 - currenttemp.duration), duration: 30, rate: currenttemp.rate }
                           : { date: now.getTime() - 3600000, duration: 30, rate: basal };
  const iobArray = [];
  for (let k = 0; k < 48; k++) {
    const f = Math.exp(-k / 26);
    const iob = r(iob0 * f, 3), activity = r(act0 * f * (1 + k / 30) * Math.exp(-k / 40), 4);
    const zt = r(iob - basal * Math.min(k, 24) * 5 / 60 * 0.6, 3);
    iobArray.push({ iob: iob, activity: activity, basaliob: r(iob * 0.3, 3), bolussnooze: 0, netbasalinsulin: 0, bolusinsulin: 0,
                    iobWithZeroTemp: { iob: zt, activity: r(activity - 0.0005 * Math.min(k, 24), 4) },
                    lastBolusTime: lastBolusTime, lastTemp: lastTemp,
                    time: new Date(now.getTime() + k * 300000).toISOString() });
  }
  const withCarbs = rnd() < 0.5;
  const carbs = withCarbs ? r(pick(10, 90), 0) : 0;
  const meal = { carbs: carbs, mealCOB: withCarbs ? r(carbs * pick(0.1, 1), 0) : 0, currentDeviation: r(pick(-6, 12), 2),
                 maxDeviation: r(pick(0, 14), 2), minDeviation: r(pick(-8, 2), 2), slopeFromMaxDeviation: r(pick(-1.5, 0), 3),
                 slopeFromMinDeviation: r(pick(0, 1.5), 3), allDeviations: [1, 2, 3], lastCarbTime: now.getTime() - 60000 * pick(5, 200),
                 bwFound: false, bwCarbs: 0, nsCarbs: carbs, boluses: 0 };
  let rT;
  try {
    rT = determine(gs, currenttemp, iobArray, profile, { ratio: 1 }, meal, tb, micro, 100, now);
  } catch (e) {
    failures++;
    continue;
  }
  if (!rT) { continue; }
  cases.push({ dbg: rT.__dbg || null, now: now.getTime(), micro: micro,
    gs: gs, meal: { carbs: meal.carbs, mealCOB: meal.mealCOB, slopeMax: meal.slopeFromMaxDeviation,
                    slopeMin: meal.slopeFromMinDeviation, lastCarbTime: meal.lastCarbTime },
    iob0: iobArray[0].iob, act: iobArray.map(function (x) { return x.activity; }),
    zt: iobArray.map(function (x) { return x.iobWithZeroTemp.activity; }),
    lastBolusTime: lastBolusTime, lastTemp: lastTemp,
    profile: { current_basal: profile.current_basal, max_basal: profile.max_basal, max_daily_basal: profile.max_daily_basal,
               max_iob: profile.max_iob, sens: profile.sens, carb_ratio: profile.carb_ratio,
               skip_neutral_temps: profile.skip_neutral_temps, enableSMB_always: profile.enableSMB_always,
               enableUAM: profile.enableUAM, carbsReqThreshold: profile.carbsReqThreshold },
    currenttemp: { duration: currenttemp.duration, rate: currenttemp.rate },
    out: { rate: rT.rate === undefined ? null : rT.rate, duration: rT.duration === undefined ? null : rT.duration,
           units: rT.units === undefined ? null : rT.units, insulinReq: rT.insulinReq === undefined ? null : rT.insulinReq,
           carbsReq: rT.carbsReq === undefined ? null : rT.carbsReq,
           eventualBG: rT.eventualBG === undefined ? null : rT.eventualBG } });
}
require('fs').writeFileSync('oref-reference.json', JSON.stringify(cases));
const kinds = {};
cases.forEach(function (x) {
  const o = x.out;
  const t = (o.units !== null ? 'microbolus + ' : '') + (o.rate === null ? 'rien' : o.rate === 0 ? 'basale zero'
    : o.rate < x.profile.current_basal ? 'basale basse' : o.rate === x.profile.current_basal ? 'basale neutre' : 'basale haute');
  kinds[t] = (kinds[t] || 0) + 1;
});
console.log('cas', cases.length, 'erreurs', failures);
console.log(JSON.stringify(kinds));
