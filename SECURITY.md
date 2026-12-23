# Security policy

Only the [latest release](https://github.com/ravindux/PairBar/releases/latest)
gets security fixes.

## Reporting a problem

Please [report it privately](https://github.com/ravindux/PairBar/security/advisories/new),
not in a public issue. It helps to include:

- your PairBar and macOS versions
- the steps that show the problem
- what someone could do with it

Remove computer names from any `--print` output first. With `--verbose` they also
appear as hex codes.

PairBar is a small project maintained in spare time. There is no promised response
time and no bounty.

## What matters most

With the Accessibility permission, PairBar can filter scroll events and send keys
and clicks. It also takes over chosen mouse buttons and the keyboard's brightness
keys, and talks to the Logitech USB dongle and to external monitors. It has no
network code. A way to make it receive typing, or to misuse its permission, is what
I most want to hear about. See also [Privacy](README.md#privacy).

The possible input freeze when that permission is removed is already known. See the
warning under [Smooth scrolling](README.md#smooth-scrolling).
