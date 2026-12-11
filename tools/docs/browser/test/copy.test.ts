// copy.ts in jsdom: the module runs once per test on the page the test writes, with a clipboard the test provides (jsdom has none).

type WriteText = (text: string) => Promise<void>;

function page(html: string): void {
  document.body.replaceChildren();
  document.body.insertAdjacentHTML('beforeend', html);
}

function clipboard(writeText: WriteText | undefined): void {
  if (writeText === undefined) {
    Reflect.deleteProperty(navigator, 'clipboard');
  } else {
    Object.defineProperty(navigator, 'clipboard', { value: { writeText }, configurable: true });
  }
}

async function run(): Promise<void> {
  await jest.isolateModulesAsync(async () => {
    await import('../src/copy');
  });
}

function buttons(): HTMLButtonElement[] {
  return Array.from(document.querySelectorAll<HTMLButtonElement>('button'));
}

// Lets the promise of writeText settle and the button's handler run.
async function settle(): Promise<void> {
  await Promise.resolve();
  await Promise.resolve();
}

afterEach(() => clipboard(undefined));

test('copy_button_copies_block_text', async () => {
  const written: string[] = [];
  clipboard(async (text) => {
    written.push(text);
  });
  page('<pre><code class="language-sh"><span class="k">echo</span> one\necho &lt;two&gt;\n</code></pre><p>after</p>');
  await run();
  const [button] = buttons();
  expect(buttons()).toHaveLength(1);
  expect(button.type).toBe('button');
  expect(button.className).toBe('copy');
  expect(button.textContent).toBe('Copy');
  expect(button.parentElement?.tagName).toBe('PRE');
  button.click();
  await settle();
  expect(written).toEqual(['echo one\necho <two>\n']);
  expect(button.textContent).toBe('Copied');
});

test('copy_button_absent_when_no_clipboard', async () => {
  clipboard(undefined);
  page('<pre><code>echo one\n</code></pre>');
  await run();
  expect(buttons()).toHaveLength(0);
  expect(document.body.innerHTML).toBe('<pre><code>echo one\n</code></pre>');
});

test('copy_button_one_per_block_and_none_for_pre_without_code', async () => {
  const written: string[] = [];
  clipboard(async (text) => {
    written.push(text);
  });
  page('<pre><code>first\n</code></pre><pre>plain\n</pre><p><code>inline</code></p><pre><code>second\n</code></pre>');
  await run();
  expect(buttons().map((b) => b.parentElement?.textContent)).toEqual(['first\nCopy', 'second\nCopy']);
  buttons()[1].click();
  await settle();
  expect(written).toEqual(['second\n']);
});

test('copy_button_asks_for_ctrl_c_when_the_write_is_refused', async () => {
  clipboard(() => Promise.reject(new Error('not allowed')));
  page('<pre><code>echo one\n</code></pre>');
  await run();
  const [button] = buttons();
  button.click();
  await settle();
  expect(button.textContent).toBe('Press Ctrl+C');
});

test('copy_button_copies_an_empty_block_as_empty_text', async () => {
  const written: string[] = [];
  clipboard(async (text) => {
    written.push(text);
  });
  page('<pre><code></code></pre>');
  await run();
  buttons()[0].click();
  await settle();
  expect(written).toEqual(['']);
});

export {};
