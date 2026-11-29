'use strict';
// Remplaçant minimal : moment(d).add(n, 'minutes').format() — format ISO à la seconde, comme moment.
module.exports = function moment(d) {
  var t = new Date(d).getTime();
  return { add: function (n, unit) { if (unit !== 'minutes') throw new Error('unité'); t += n * 60000; return this; },
           format: function () { return new Date(Math.floor(t / 1000) * 1000).toISOString().replace('.000Z', '+00:00'); } };
};
