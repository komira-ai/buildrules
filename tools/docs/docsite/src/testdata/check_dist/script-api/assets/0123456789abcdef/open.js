// Marks the navigation open.
export function open(nav) {
  if (nav !== null) nav.classList.add('open');
  nav.innerHTML += '';
}
