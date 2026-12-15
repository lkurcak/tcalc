# Friction log

What got in the way of writing tcalc in T, with the code that hit it.
Each entry is labelled:

- **gap**: T should have it;
- **by design**: T leaves it out on purpose, and the entry says what that
  costs here;
- **unsure**: not clear which.

The log is evidence for t-lang's plans, not a design for them.

Written against `t` 0.26.0.

## No stdin — gap

T has no way to read input, so tcalc can't be a calculator you type into.
Its lines are string literals in `main.t`, and its output is checked
against a file:

```rust,ignore
calc(&mut env, "x = 2 * 3");
calc(&mut env, "x * x");
```

Because each line is a `&'static str`, the program never has to own a
line it read, which is where real input would make a difference: the
variables already copy their names into `String`s (`Env::set`), so that
part would carry over.

**Fixed in 0.32.0** (t-lang step 19, `docs/19-std-io.md`): `main` is given
the `Os`, and reads lines with `stdin.read_line(&mut line)?`. It did carry
over: the line is one `String`, read into again and again, and nothing
else changed. The lines that were in `main.t` are `tests/input.txt`.

## No `?` — gap

Every fallible call is a four-line `match`. `parser.t` has twelve of
these, and `eval.t` two:

```rust,ignore
let rhs = match self.term() {
    Result::Ok(e) => e,
    Result::Err(e) => return Result::Err(e),
};
```

and a call made only for its error is the same with `()`:

```rust,ignore
match self.bump() {
    Result::Ok(()) => {},
    Result::Err(e) => return Result::Err(e),
}
```

About a third of `parser.t` is this. The docs (`05.1-control-flow.md`) say
`?` waits for a trait that says what can be returned early.

**Fixed in 0.27.0** (t-lang step 15, `docs/15-try.md`): each of these is
now `self.term()?` or `self.bump()?;`. `parser.t` and `eval.t` lost 66
lines, and the code has 42 `Result::`/`Option::` left of 120.

## No formatting, and `print_str` prints whole lines — gap

There's no `format!`, no `Display`, no way to turn an integer into text,
and `print_str` prints one line per call, so a line of output made of
pieces has to be built in a `String` first. tcalc has its own integer to
decimal:

```rust,ignore
fn push_digits(out: &mut String, m: { v: i64 | v <= 0 }) with {alloc, panic} {
    if m <= -10 {
        push_digits(out, m / 10);
    }
    let digit = -(m % 10);
    out.push((digit as u32 + 0x30) as char);
}
```

(The refinement made writing it pleasant: the checker proves `m / 10`,
`m % 10` and the negation can't go wrong, and working with `-|n|` handles
the least `i64`. But every program will write this.)

Printing `> ` before a line takes a `String`, a `push_str` and a `free`
too (`calc` in `main.t`).

## `?` while holding something linear — by design, costly (fixed in 0.33.0)

Since 0.32.0 output goes through `std`'s `Stdout`, and each write gives a
`Result` that `?` passes on. But `?` returns early, and `main` holds the
`Env`, which isn't `Discard`, so `main` can't use `?` while it does. The
lines moved into a function of their own that borrows the `Env`, and
`main` frees it after:

```rust,ignore
fn main(os: Os) -> Result<(), std::io::Error> with {alloc, panic} {
    let mut out = os.stdout;
    let mut env = Env::new();
    let done = examples(&mut out, &mut env);
    env.free();
    done
}
```

The REPL made it two: `main` owns the `Env` and the line it reads into,
and `repl` borrows both, with every `?`. `calc` does the same with the
`String` it builds: it writes it, frees it,
and only then passes the write's result on. It's sound, and the reason
is right, but it's ceremony every function owning a `String` and writing
will have. t-lang's docs/19-std-io.md lists the ways out (destructors,
`defer`, `try` blocks).

**Fixed in 0.33.0** (t-lang step 20, destructors): a `String` and a
`List` are `Discard`, freed where they're dropped, so `Env` derives
`Discard`, `Env::free` is gone, `repl` is back in `main` with its `?`s,
and `calc` writes its text with `out.line(&text.as_str())` as its last
expression. No `free` is left in tcalc.

## Can't tell a terminal from a pipe — fixed in 0.63.0

At a terminal, what's typed is echoed after the `> `, so the output reads
as a transcript. Piped from `tests/input.txt`, it's only prompts and
answers, and an error's `^` points at nothing. tcalc can't echo its input
only when it isn't a terminal, as T has no `isatty`, so `tests/run.sh`
puts the input back in with `awk`. Small, but every REPL wants it.

**Fixed in 0.63.0** (t-lang step 47, `docs/47-io.md`): `os.stdin.is_terminal()`.
tcalc echoes each line when its input isn't a terminal, and the `awk` is
gone. Its loop is now generic over a `core::io::Read` and `Write`, so a
test runs a whole session in memory (`a_session_reads_as_at_a_terminal`).

## Every `String` must be freed by hand — by design

`String` isn't `Discard`, so each one is used up by `free()`. `calc` makes
two per line and frees both; `Env` holds names, so it isn't `Discard`
either, and takes them apart to free them:

```rust,ignore
pub fn free(self) {
    let Env { vars } = self;
    vars.free_with(|v| {
        let Var { name, .. } = v;
        name.free();
    });
}
```

This is linearity working as meant: forgetting a `free` is a compile
error, not a leak. The cost is the lines above and a `free` after each
`print_str(s.as_str())`. Nothing is needed for the syntax tree: `Expr` is
`#[derive(Discard)]` and holds only `Box`es, `i64`s and `&str`s, so it's
freed when it goes out of scope, which is as easy as in a GC'd language.

## Positions in a line need `with panic` — unsure

The tokenizer keeps `at`, the byte it's up to, and adds to it as it skips
a token:

```rust,ignore
fn skip(&mut self, n: usize) with panic {
    let rest = self.rest;
    self.rest = rest.split_at(n).expect("skipping whole characters").tail;
    self.at = self.at + n;
}
```

`at + n` is at most the line's length, so it can't overflow, but nothing
can say so: a refinement can't name `rest.len()` (measures don't exist
yet, `08-refinement-types.md`). Likewise the `expect` can't fail, as `n`
counts whole characters, but `split_at` gives an `Option`. So the
tokenizer says `with panic`, and so does everything that calls it, though
none of it can panic. A gap if measures are coming; by design if `with
panic` is the honest answer here.

**Measures arrived in 0.34.0** (t-lang step 21, `docs/21-measures.md`),
and don't fix this yet. A refinement can now say `n <= self.rest.len()`,
but `skip` can't show that the new `rest` is `n` bytes shorter: it comes
out of `split_at`, an `Option`, because `n` must be where a character
starts, which isn't a measure (it has an argument), and a refinement
can't be inside the `Option` to relate the halves to `rest` (no
refinements in type arguments). Both are listed as missing there. So the
tokenizer still says `with panic`; what changed is that the reason is
now one the docs name, not "measures don't exist".

**Lengths arrived in 0.72.0** (t-lang step 56): a refinement can name a
field, and `split_at`'s halves say how long they are, so `tail.len() + n
== rest.len()` is known, and `at + rest.len()` could be a field's
invariant that makes `at + n` provably fit. The `expect` stays: whether
`n` is where a character starts isn't in the logic, so `split_at` is
still an `Option` here. The tokenizer keeps `with panic` (inferred) for
that one reason now.

## `Box::new` is `with {alloc, panic}` — by design

The parser builds `Box`es, so it says `with {alloc, panic}`: running out
of memory aborts. That's honest, but it means the parser's type can't
tell "may abort on out-of-memory" from "has a bug that panics". Together
with the entry above, only the evaluator ends up with a type saying it
can't panic.

## No hash map — gap

Variables are a `List` searched front to back (`Env::get`, `Env::set`).
Fine for a calculator; a map would need hashing or `Ord` on keys, and a
`List<(String, i64)>` would need tuples, so it's a `struct Var`.

**Fixed with t 0.40.0** (t-lang steps 26–27, packages and git dependencies):
the variables are a `hashmap::Map<String, i64>` from
[t-libs](https://github.com/lkurcak/t-libs), a T library depending on
nothing but `core` and `alloc`, named in `t.toml` by its commit:

```toml
[dependencies]
hashmap = { git = "https://github.com/lkurcak/t-libs", rev = "<full hash>" }
```

`Env::get(name: &str)` asks the map about the `&str` directly, without
making a `String` of it (the library's `Probe` trait), and `struct Var` is
gone. What writing the library ran into is in its own `FRICTION.md`.

## No pattern guards — by design

Taking a digit in the tokenizer wants `Option::Some(c) if c.is_ascii_digit()`;
without guards it's a nested `match` (which, as a bonus, tells the checker
`c` is between `'0'` and `'9'`, so `c as u32 - 0x30` can't underflow):

```rust,ignore
let digit = match self.rest.chars().next() {
    Option::Some(c) => match c {
        '0'..='9' => (c as u32 - 0x30) as i64,
        _ => break,
    },
    Option::None => break,
};
```

`02-adts.md` leaves guards out because they make exhaustiveness
approximate. The cost here was small.

## No test command — fixed in 0.44.0

`tests/run.sh` runs `t check`, `t fmt --check` and the program, and diffs
the output against `tests/expected.txt`. It also fails on warnings, which
`t check` prints but doesn't fail on, so it has to look at what `t check`
printed. Something like `t test`, or the `// expect:` comments the
compiler's own tests use, would replace it.

Since t 0.44.0: `#[test]`s in `main.t` check `answer` (what `calc` writes,
split off so a test needs no `Stdout`), and `t check --deny-warnings`
replaced looking at what `t check` printed. The transcript stays a script's:
a test gets no `Os`, so nothing tests what the REPL reads and writes.

**Fixed in t 0.140.0** (step 132, transcripts): `main.run`, beside
`main.t`, holds the session, `  $ tcalc < tests/input.txt` and what it
writes; `t test` runs it after the tests, and `t test --bless` rewrites
it. `tests/expected.txt` and the script's `diff` are gone.

Two small things, from writing them:

- `assert_eq` takes references, so comparing strings is
  `assert_eq(&got.as_str(), &want[i])`: a `&&str`. Unsure; the price of no
  macros.
- A failure inside the `answers` helper is shown at the helper's
  `assert_eq`, the innermost call outside core, not at the test that
  called it: which row failed is only in the values shown. Unsure; a test
  with one `answers` call each keeps it readable.
  **Fixed in t 0.48.0** (step 34): `answers` says `#[blame_caller]`, so a
  failure in it is shown at the test's call.

## Installing a pinned `t` — not friction

The release binaries have SHA-256 digests (`gh release view v0.26.0 -R
lkurcak/t-lang --json assets`), so CI downloads one by URL and checks it,
with no Rust toolchain. Locally, a Homebrew install had stayed at 0.23.0
while 0.26.0 was out, which is Homebrew's way, not T's.

## A box for each node — fixed in 0.36.0

`Expr` held its operands in `Box`es, one allocation and one free per node,
though every tree lives exactly as long as its line. With
`alloc::arena::Arena` (t 0.36.0) the parser puts nodes in an arena that
`calc` makes for each line, and `Expr<'a>` holds `&'a Expr<'a>`s. One
lifetime does for both the line's text and the arena, as `&'a str` is
covariant; `Expr` became `Copy`; `eval.t` didn't change. What was left,
`Arena<Expr<'a>>` written three times with no type aliases, is
`Nodes<'a>` since t 0.38.0: `pub type Nodes<'a> = Arena<Expr<'a>>;` in
`parser.t`. `main` doesn't name it, as `Arena::new()`'s type is inferred.

## `with` on every function — fixed in 0.37.0

Every function that could panic or allocate said so, `with {alloc,
panic}` on most of the parser and `main`, though nothing outside tcalc
calls any of them. Since t 0.37.0 a function that isn't exported has the
effects its body has: tcalc writes no `with` at all now, and nothing else
changed. The parser's functions call each other (`expr` → `term` →
`unary` → `atom` → `expr`), and get theirs together. Hovering a function
in an editor shows what was inferred.

## No `if let`, `let .. else` or `while let` — fixed in 0.41.0

An early return when something isn't there was a `match` with an arm for
each case, and a loop that runs while a pattern matches was a `loop` with
a `match` whose other arm leaves it:

```rust,ignore
let c = match self.rest.chars().next() {
    Option::Some(c) => c,
    Option::None => return Result::Ok(Token { tok: Tok::End, at }),
};
loop {
    match self.rest.chars().next() {
        Option::Some(' ' | '\t') => self.skip(1),
        _ => return,
    }
}
```

Since 0.41.0 (t-lang step 28) they're `let .. else` and `while let`:

```rust,ignore
let Option::Some(c) = self.rest.chars().next() else {
    return Result::Ok(Token { tok: Tok::End, at });
};
while let Option::Some(' ' | '\t') = self.rest.chars().next() {
    self.skip(1);
}
```

The digit loop shows what a pattern still says to the checker: after
`let '0'..='9' = c else { break };`, it knows `c` is a digit, so `c as u32
- 0x30` can't go below 0. The parser's nested "is this `name =`?" match
became two `if let`s: 29 lines became 14.

## Expected, but didn't hurt

- **Tuples.** `Lexer::next` gives a `Token { tok, at }`, which reads
  better than a tuple would. (T has tuples since 0.74.0; `Token` stays
  named. `split_at` gives a pair now: `.0` and `.1` for `.head` and
  `.tail`.)
- **`Clone`.** Never needed: names are copied with `String::from`.
