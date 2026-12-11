// docs-menu.ts in jsdom: the module runs once per test on the page the test writes, with a matchMedia the test provides (jsdom
// has none) whose answer the test sets and changes.

const MENU = '<details class="docs-menu" open><summary>Pages</summary><ul><li><a href="/a/">A</a></li></ul></details>';

class Query {
  readonly queries: string[] = [];
  private listeners: Array<() => void> = [];
  constructor(public matches: boolean) {}
  install(): void {
    const self = this;
    Object.defineProperty(window, 'matchMedia', {
      configurable: true,
      value: (query: string) => {
        self.queries.push(query);
        return {
          get matches() {
            return self.matches;
          },
          addEventListener: (type: string, listener: () => void) => {
            expect(type).toBe('change');
            self.listeners.push(listener);
          },
        };
      },
    });
  }
  resize(matches: boolean): void {
    this.matches = matches;
    for (const l of this.listeners) l();
  }
}

function page(html: string): void {
  document.body.replaceChildren();
  document.body.insertAdjacentHTML('beforeend', html);
}

function menu(): HTMLDetailsElement {
  return document.querySelector('details.docs-menu') as HTMLDetailsElement;
}

async function run(): Promise<void> {
  await jest.isolateModulesAsync(async () => {
    await import('../src/docs-menu');
  });
}

afterEach(() => {
  Reflect.deleteProperty(window, 'matchMedia');
});

test('menu_open_in_markup', async () => {
  const q = new Query(true);
  q.install();
  page(MENU);
  expect(menu().open).toBe(true);
  await run();
  expect(q.queries).toEqual(['(min-width: 60rem)']);
  expect(menu().open).toBe(true);
});

test('menu_opened_at_60rem_or_more_even_when_the_markup_has_it_closed', async () => {
  const q = new Query(true);
  q.install();
  page('<details class="docs-menu"><summary>Pages</summary></details>');
  expect(menu().open).toBe(false);
  await run();
  expect(menu().open).toBe(true);
});

test('menu_closed_below_60rem', async () => {
  const q = new Query(false);
  q.install();
  page(MENU);
  await run();
  expect(q.queries).toEqual(['(min-width: 60rem)']);
  expect(menu().open).toBe(false);
});

test('menu_follows_the_width_across_60rem', async () => {
  const q = new Query(false);
  q.install();
  page(MENU);
  await run();
  q.resize(true);
  expect(menu().open).toBe(true);
  q.resize(false);
  expect(menu().open).toBe(false);
});

test('menu_left_as_the_markup_has_it_without_matchMedia', async () => {
  page(MENU);
  await run();
  expect(menu().open).toBe(true);
});

test('menu_absent_asks_nothing', async () => {
  const q = new Query(false);
  q.install();
  page('<details class="other" open><summary>x</summary></details>');
  await run();
  expect(q.queries).toEqual([]);
  expect((document.querySelector('details') as HTMLDetailsElement).open).toBe(true);
});

export {};
