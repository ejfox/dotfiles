#!/bin/bash
# Keeps money and relationship stuff out of the MOTD prompts (these end up on screen,
# on stream, and on the pixel canvas). Used by .startup.sh, cipher-daily, morning-ritual.

MOTD_PRIVATE_WORDS='past due|overdue|credit card|mastercard|visa|amex|capital one|bank|loan|debt|mortgage|rent|payment|pay|bill|bills|invoice|tax|taxes|irs|salary|paycheck|venmo|paypal|zelle|refund|insurance|budget|girlfriend|boyfriend|partner|wife|husband|ex|dating|date night|anniversary|breakup|divorce|relationship|couples|therapy|therapist'

# Drops any line that mentions one of the words.
strip_private() { grep -viwE "$MOTD_PRIVATE_WORDS"; }

# Catches what the word list misses.
MOTD_PRIVATE_RULE="Never mention or hint at personal finances (bills, debts, cards, payments, income) or relationships (dating, partners, family, friends, private conversations), or health. If something above touches those, ignore it completely and use something else. Never say you left anything out."

# The lines stay on screen for hours, and a blank section can just mean a fetch failed.
MOTD_TRUE_RULE="Only say what the text above supports. Missing or empty information means unknown, never that he did nothing. Do not write that nothing was made, cut, shot or finished. This stays on screen for hours, so no countdowns or relative times (in ninety minutes, three days ago)."
