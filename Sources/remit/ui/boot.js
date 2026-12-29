// Runs before the page paints so a dark-theme user never sees a white flash.
(function () {
  var q = new URLSearchParams(location.search).get('theme');
  if (q === 'dark' || q === 'light') localStorage.setItem('remit-theme', q);
  var t = localStorage.getItem('remit-theme') || (matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light');
  document.documentElement.dataset.theme = t;
})();
