// The docs menu, `<details class="docs-menu">`: open in the markup, which is what a wide screen and a browser with no script
// show. Below 60rem, where the list of pages no longer sits beside the page, this closes it; when the window grows to 60rem or
// more it opens it again. A browser without matchMedia keeps it as the markup has it, open. Nothing moves on scroll.

// The width from which the menu sits beside the page.
const WIDE = '(min-width: 60rem)';

const menu = document.querySelector<HTMLDetailsElement>('details.docs-menu');
if (menu !== null && typeof window.matchMedia === 'function') {
  const wide = window.matchMedia(WIDE);
  const sync = (): void => {
    menu.open = wide.matches;
  };
  sync();
  wide.addEventListener('change', sync);
}

export {};
