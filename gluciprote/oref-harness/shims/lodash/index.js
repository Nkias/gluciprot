'use strict';
// Remplaçant minimal de lodash pour le banc d'essai (fonctions utilisées par oref0/lib).
function iter(f) { return typeof f === 'function' ? f : function (o) { return o[f]; }; }
module.exports = {
  forEach: function (c, fn) {
    if (Array.isArray(c)) { for (var i = 0; i < c.length; i++) { if (fn(c[i], i, c) === false) break; } }
    else if (c) { Object.keys(c).forEach(function (k) { fn(c[k], k, c); }); }
    return c;
  },
  sortBy: function (a, f) {
    var g = iter(f);
    return (a || []).map(function (v, i) { return { v: v, i: i, k: g(v) }; })
      .sort(function (x, y) { return x.k < y.k ? -1 : x.k > y.k ? 1 : x.i - y.i; }).map(function (x) { return x.v; });
  },
  isEmpty: function (o) { return o == null || (Array.isArray(o) ? o.length === 0 : Object.keys(o).length === 0); },
  maxBy: function (a, f) { var g = iter(f), best; (a || []).forEach(function (v) { if (best === undefined || g(v) > g(best)) best = v; }); return best; },
  cloneDeep: function (o) { return structuredClone(o); },
  endsWith: function (s, e) { return String(s).endsWith(e); }
};
