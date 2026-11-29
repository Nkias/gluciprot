'use strict';
// Banc d'essai de bout en bout : historique brut (glycémies, bolus, basales temporaires, glucides) -> calculs
// d'origine d'oref0 (lib/iob, lib/glucose-get-last, lib/determine-basal/cob, determine-basal) -> décision.
// Seule différence voulue avec lib/meal/total.js : l'heure des calculs de glucides est fixée à « maintenant »
// à chaque appel (le code d'origine laisse traîner l'heure de l'appel précédent).
const L = '../oref0-source/lib/';
const getIob = require(L + 'iob');
const getLastGlucose = require(L + 'glucose-get-last');
const detect = require(L + 'determine-basal/cob');
const determine = require(L + 'determine-basal/determine-basal');
const tb = require(L + 'basal-set-temp');
let seed = 20261116;
function rnd() { seed = (seed * 1664525 + 1013904223) % 4294967296; return seed / 4294967296; }
function pick(a, b) { return a + (b - a) * rnd(); }
function r(x, d) { const s = Math.pow(10, d || 0); return Math.round(x * s) / s; }
const iso = function (ms) { return new Date(ms).toISOString(); };
const cases = [];
let failures = 0;
for (let n = 0; n < 400; n++) {
  // Fenêtre de calcul (5 h avant, 4 h après) sans minuit local : oref0 y découpe les basales et en perd des morceaux.
  const now = Date.parse('2026-11-15T05:00:00Z') + Math.floor(pick(0, 13 * 3600)) * 1000;
  const basal = r(pick(0.4, 2.2), 2);
  const sens = r(pick(15, 60), 0);
  const profile = {
    dia: 6, curve: 'rapid-acting', current_basal: basal, basalprofile: [{ i: 0, minutes: 0, rate: basal, start: '00:00:00' }],
    isfProfile: { sensitivities: [{ i: 0, offset: 0, sensitivity: sens, start: '00:00:00' }] },
    max_basal: r(pick(2, 6), 1), max_daily_basal: basal, max_iob: r(pick(3, 12), 1),
    sens: sens, carb_ratio: r(pick(4, 15), 1), min_bg: 100, max_bg: 100, target_bg: 100,
    max_daily_safety_multiplier: 3, current_basal_safety_multiplier: 4, skip_neutral_temps: false,
    enableSMB_always: rnd() < 0.7, enableSMB_with_COB: true, enableSMB_after_carbs: true, enableSMB_with_temptarget: false,
    enableUAM: rnd() < 0.8, allowSMB_with_high_temptarget: false, maxSMBBasalMinutes: 30, maxUAMSMBBasalMinutes: 30,
    SMBInterval: 3, bolus_increment: 0.05, carbsReqThreshold: 1, remainingCarbsCap: 90, maxCOB: 120, min_5m_carbimpact: 8,
    temptargetSet: false, autosens_max: 1.2, autosens_min: 0.7, out_units: 'mg/dL', A52_risk_enable: false,
    exercise_mode: false, half_basal_exercise_target: 160, sensitivity_raises_target: false, resistance_lowers_target: false,
    adv_target_adjustments: false, noisyCGMTargetMultiplier: 1.3, remainingCarbsFraction: 1
  };
  // Glycémies : une toutes les 5 min environ sur 8 h, quelques trous, de la plus récente à la plus ancienne.
  const readings = [];
  let g = pick(80, 260), drift = pick(-3, 3);
  const first = now - 60000 * pick(0.5, 4);
  for (let k = 96; k >= 0; k--) {
    if (rnd() < 0.1) { drift = pick(-5, 6); }
    g = Math.min(330, Math.max(55, g + drift + pick(-2, 2)));
    if (k > 0 && rnd() < 0.07) { continue; }
    const t = Math.round(first - k * 300000 + (k > 0 ? pick(-10, 10) * 1000 : 0));
    readings.unshift({ date: t, mgdl: Math.round(g) });
  }
  // Bolus, basales temporaires, glucides.
  const boluses = [];
  const nb = Math.floor(pick(0, 6));
  for (let k = 0; k < nb; k++) { boluses.push({ date: Math.round(now - 60000 * pick(1, 420)), units: r(pick(0.3, 7), 2) }); }
  if (rnd() < 0.5) { boluses.push({ date: Math.round(now - 60000 * pick(0.5, 12)), units: r(pick(0.05, 0.6), 2) }); }
  const temps = [];
  let t = now - 60000 * pick(120, 300);
  while (t < now) {
    const minutes = Math.round(pick(5, 45));
    if (rnd() < 0.75) { temps.push({ start: Math.round(t), minutes: minutes, rate: rnd() < 0.3 ? 0 : r(pick(0, profile.max_basal), 2) }); }
    t += 60000 * (minutes - (rnd() < 0.2 ? pick(0, 5) : 0) + (rnd() < 0.3 ? pick(0, 20) : 0));
  }
  const carbs = [];
  const nc = Math.floor(pick(0, 4));
  for (let k = 0; k < nc; k++) { carbs.push({ date: Math.round(now - 60000 * pick(2, 420)), grams: r(pick(5, 80), 0) }); }
  const micro = rnd() < 0.85;

  // Mise au format d'oref0.
  const history = boluses.map(function (b) { return { _type: 'Bolus', timestamp: iso(b.date), amount: b.units, ms: b.date }; })
    .concat(temps.map(function (x) { return { eventType: 'Temp Basal', rate: x.rate, duration: x.minutes, timestamp: iso(x.start), ms: x.start }; }))
    .sort(function (a, b) { return b.ms - a.ms; });
  const glucose = function () { return readings.map(function (x) { return { glucose: x.mgdl, date: x.date, dateString: iso(x.date) }; }); };
  const copy = function (o) { return JSON.parse(JSON.stringify(o)); };
  let rT, gs, iobArray, meal;
  try {
    gs = getLastGlucose(glucose());
    gs.noise = 1;
    iobArray = getIob({ history: copy(history), profile: copy(profile), clock: iso(now) });
    // lib/meal/total.js, avec l'heure fixée à maintenant à chaque appel.
    const mealProfile = copy(profile);
    const cobInputs = function (mealTime, ciTime) {
      const o = { glucose_data: glucose(), iob_inputs: { profile: mealProfile, history: copy(history), clock: iso(now) },
                  basalprofile: mealProfile.basalprofile, mealTime: mealTime };
      if (ciTime !== undefined) { o.ciTime = ciTime; }
      return o;
    };
    let total = 0, mealCOB = 0, toRemove = 0, lastCarbTime = 0;
    carbs.slice().sort(function (a, b) { return b.date - a.date; }).forEach(function (c) {
      if (c.date > now - 6 * 3600000 && c.date <= now && c.grams >= 1) {
        total += c.grams;
        lastCarbTime = Math.max(lastCarbTime, c.date);
        const my = Math.max(0, total - detect(cobInputs(c.date)).carbsAbsorbed);
        if (!isNaN(my)) { mealCOB = Math.max(mealCOB, my); }
        if (my < mealCOB) { toRemove += c.grams; } else { toRemove = 0; }
      }
    });
    total -= toRemove;
    const c = detect(cobInputs(now - 6 * 3600000, now));
    mealCOB = Math.min(profile.maxCOB, mealCOB);
    if (c.currentDeviation === undefined || c.currentDeviation === null) { mealCOB = 0; }
    meal = { carbs: Math.round(total * 1000) / 1000, mealCOB: Math.round(mealCOB),
             slopeFromMaxDeviation: Math.round(c.slopeFromMaxDeviation * 1000) / 1000,
             slopeFromMinDeviation: Math.round(c.slopeFromMinDeviation * 1000) / 1000,
             lastCarbTime: lastCarbTime, bwFound: false, bwCarbs: 0 };
    // Basale temporaire en cours, vue par la pompe.
    let currenttemp = { duration: 0, rate: 0, temp: 'absolute' };
    temps.forEach(function (x, i) {
      const end = Math.min(x.start + x.minutes * 60000, i + 1 < temps.length ? temps[i + 1].start : Infinity);
      if (x.start <= now && end > now) { currenttemp = { duration: Math.round((end - now) / 60000), rate: x.rate, temp: 'absolute' }; }
    });
    rT = determine(gs, currenttemp, iobArray, profile, { ratio: 1 }, meal, tb, micro, 100, new Date(now));
    const v = function (x) { return x === undefined ? null : x; };
    cases.push({ now: now, micro: micro, readings: readings, boluses: boluses, temps: temps, carbs: carbs,
      currenttemp: { duration: currenttemp.duration, rate: currenttemp.rate },
      profile: { current_basal: basal, max_basal: profile.max_basal, max_daily_basal: profile.max_daily_basal,
                 max_iob: profile.max_iob, sens: sens, carb_ratio: profile.carb_ratio,
                 enableSMB_always: profile.enableSMB_always, enableUAM: profile.enableUAM },
      mid: { glucose: gs.glucose, delta: gs.delta, short: gs.short_avgdelta, long: gs.long_avgdelta, gsDate: gs.date,
             iob: iobArray[0].iob, act: iobArray.map(function (x) { return x.activity; }),
             zt: iobArray.map(function (x) { return x.iobWithZeroTemp.activity; }),
             lastBolusTime: iobArray[0].lastBolusTime,
             lastTemp: iobArray[0].lastTemp && iobArray[0].lastTemp.rate !== undefined
               ? { date: iobArray[0].lastTemp.date, duration: iobArray[0].lastTemp.duration, rate: iobArray[0].lastTemp.rate } : null,
             carbs: meal.carbs, mealCOB: meal.mealCOB, slopeMax: meal.slopeFromMaxDeviation, slopeMin: meal.slopeFromMinDeviation },
      out: { rate: v(rT.rate), duration: v(rT.duration), units: v(rT.units), insulinReq: v(rT.insulinReq),
             carbsReq: v(rT.carbsReq), eventualBG: v(rT.eventualBG) } });
  } catch (e) {
    failures++;
    if (failures < 4) { console.log('erreur', e.stack.split('\n').slice(0, 4).join(' | ')); }
  }
}
require('fs').writeFileSync('oref-e2e.json', JSON.stringify(cases));
const kinds = {};
cases.forEach(function (x) {
  const o = x.out;
  const k = (o.units !== null ? 'microbolus + ' : '') + (o.rate === null ? 'rien' : o.rate === 0 ? 'basale zero'
    : o.rate < x.profile.current_basal ? 'basale basse' : o.rate === x.profile.current_basal ? 'basale neutre' : 'basale haute');
  kinds[k] = (kinds[k] || 0) + 1;
});
console.log('cas', cases.length, 'erreurs', failures);
console.log(JSON.stringify(kinds));
console.log('avec glucides restants', cases.filter(function (x) { return x.mid.mealCOB > 0; }).length);
