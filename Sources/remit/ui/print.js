// The customer's copy of an invoice: its one button prints the page.
document.addEventListener('click', function (e) {
  if (e.target.closest('[data-print]')) window.print();
});
