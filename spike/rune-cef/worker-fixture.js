"use strict";

self.addEventListener("message", event => {
  const count = event.data;
  if (!Number.isSafeInteger(count) || count < 0 || count > 100000) {
    self.postMessage({ type: "error" });
    return;
  }
  self.postMessage({ type: "result", sum: (count * (count + 1)) / 2 });
});
