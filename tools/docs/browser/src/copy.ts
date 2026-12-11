// A copy button on each code block of a page, the `<pre><code>` that docsite renders: a click puts the text of the block on the
// clipboard. A browser without the clipboard API gets no button, so the page reads as it does with no script. The button is made
// with the DOM, not from a string of markup, and carries no style of its own: the site's style sheet places it by its class.

// What the button says before a click, after the text is on the clipboard, and when the browser refused to write it.
const LABEL = 'Copy';
const DONE = 'Copied';
const REFUSED = 'Press Ctrl+C';

function addButton(code: HTMLElement, clipboard: Clipboard): void {
  const button = document.createElement('button');
  button.type = 'button';
  button.className = 'copy';
  button.textContent = LABEL;
  button.addEventListener('click', () => {
    clipboard.writeText(code.textContent as string).then(
      () => {
        button.textContent = DONE;
      },
      () => {
        button.textContent = REFUSED;
      },
    );
  });
  (code.parentElement as HTMLPreElement).appendChild(button);
}

const clipboard = navigator.clipboard as Clipboard | undefined;
if (clipboard !== undefined) {
  for (const code of document.querySelectorAll<HTMLElement>('pre > code')) addButton(code, clipboard);
}

export {};
