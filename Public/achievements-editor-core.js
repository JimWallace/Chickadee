// @ts-check
// Public/achievements-editor-core.js
//
// The decisions behind the composable Achievements editor
// (achievements-editor.js): how a row is summarised for the table, which
// signals a scope may offer, how a condition row serialises, what a Save must
// refuse, and how a failed PUT is worded. Nothing here touches the DOM. Every
// input is a plain value the wiring reads off the page, so the rules run
// under node (achievements-editor-core.test.mjs) and the wiring keeps only
// element lookups, cloning and event listeners.
//
// Labels for record dimensions are NOT here: the wiring reads them off the
// "Ranked by" select so RecordDimensionPresentation stays the single source
// of truth (RecordDimensionCoverageTests pins that no JS hand-types one).
(function () {
    'use strict';

    var SCOPE_LABEL = {
        individual: 'This student', classWide: 'The class', record: 'Class record'
    };
    var CMP_LABEL = { atLeast: '≥', atMost: '≤', equals: '=' };
    var NAME_REQUIRED = 'Name is required.';
    var DELETED_SECTION = 'Deleted section';

    function n(v) { return v == null ? '' : v; }

    /// Every fact about one signal, read off a rendered <option>'s data
    /// attributes so AchievementSignalPresentation stays the single source of
    /// truth. `option` needs only `value`, `text` and `getAttribute`.
    function signalMetaFromOption(option) {
        return {
            label: option.text, unit: option.getAttribute('data-unit') || '',
            scopes: (option.getAttribute('data-scope') || '').split(/\s+/),
            refControl: option.getAttribute('data-ref-control') || '',
            refField: option.getAttribute('data-ref-field') || '',
            refLabel: option.getAttribute('data-ref-label') || '',
            refPlaceholder: option.getAttribute('data-ref-placeholder') || '',
            refReplacesValue: option.getAttribute('data-ref-replaces-value') === 'true'
        };
    }

    /// signal value -> meta, for every option in `options`.
    function signalMetaFromOptions(options) {
        var out = {};
        Array.prototype.forEach.call(options, function (o) {
            out[o.value] = signalMetaFromOption(o);
        });
        return out;
    }

    /// May a signal be chosen under `scope`? A signal the dropdown knows
    /// nothing about is allowed everywhere, as before.
    function isSignalAllowed(meta, scope) {
        return !meta || !meta.scopes || meta.scopes.indexOf(scope) >= 0;
    }

    /// The signal a condition row should show under `scope`: its current one
    /// when that is allowed, otherwise the first allowed value in `values`
    /// (menu order), or the current one when nothing is allowed.
    function signalForScope(current, values, signalMeta, scope) {
        var meta = signalMeta[current];
        if (meta && meta.scopes && meta.scopes.indexOf(scope) < 0) {
            var first = values.filter(function (v) {
                return isSignalAllowed(signalMeta[v] || {}, scope);
            })[0];
            if (first != null) return first;
        }
        return current;
    }

    /// signal value -> the levels it may be used at, read off each option's
    /// `data-levels` (AchievementSignal.allowedLevels). Kept apart from the
    /// signal meta: the level is a fact of the page, not of a scope change.
    function signalLevelsFromOptions(options) {
        var out = {};
        Array.prototype.forEach.call(options, function (o) {
            out[o.value] = (o.getAttribute('data-levels') || '').split(/\s+/).filter(Boolean);
        });
        return out;
    }

    /// May a signal be chosen on a page at `level`? A page with no level, or
    /// a signal with no levels, allows it, as before levels existed.
    function isSignalAtLevel(levels, level) {
        return !level || !levels || !levels.length || levels.indexOf(level) >= 0;
    }

    /// The signal a condition row should show on a page at `level`: its
    /// current one when the level allows it, otherwise the first value in
    /// `values` (menu order) that it allows, or the current one when none is.
    function signalForLevel(current, values, signalLevels, level) {
        if (isSignalAtLevel(signalLevels[current], level)) return current;
        var first = values.filter(function (v) { return isSignalAtLevel(signalLevels[v], level); })[0];
        return first != null ? first : current;
    }

    /// signal value -> the course condition field it also needs, read off
    /// each option's `data-course-field` (AchievementSignalPresentation).
    function signalCourseFieldsFromOptions(options) {
        var out = {};
        Array.prototype.forEach.call(options, function (o) {
            out[o.value] = o.getAttribute('data-course-field') || '';
        });
        return out;
    }

    /// The course target select's value for a stored condition: "" for every
    /// assignment, "kind:ref" for a section or a concept, and "assignments:"
    /// for a chosen list, whose ids live in the checklist instead.
    function courseTargetValue(cond) {
        if (!cond || !cond.targetKind) return '';
        if (cond.targetKind === 'assignments') return 'assignments:';
        return cond.targetKind + ':' + n(cond.targetRef);
    }

    /// The public IDs a stored "Chosen assignments" condition lists.
    function pickedAssignments(cond) {
        if (!cond || cond.targetKind !== 'assignments') return [];
        return n(cond.targetRef).split(',').map(function (s) { return s.trim(); })
            .filter(function (s) { return s.length > 0; });
    }

    /// `cond` with the course fields a course condition row holds: the set
    /// it counts over, and the one extra field its signal needs.
    function withCourseFields(cond, fields, courseField) {
        var target = fields.target || '';
        if (target) {
            var i = target.indexOf(':');
            cond.targetKind = target.slice(0, i);
            cond.targetRef = cond.targetKind === 'assignments'
                ? (fields.picked || []).join(',') : target.slice(i + 1);
        }
        if (courseField === 'gradeFloor') { cond.gradeFloor = Number(fields.floor || 0); }
        var ref = (fields.achievementRef || '').trim();
        if (courseField === 'achievementRef' && ref) { cond.achievementRef = ref; }
        return cond;
    }

    /// What a course condition counts over, for the Earned-when cell.
    /// `labels` maps a target select value to its option text.
    function courseTargetLabel(cond, labels) {
        if (cond.targetKind === 'assignments') {
            var count = pickedAssignments(cond).length;
            return count + (count === 1 ? ' chosen assignment' : ' chosen assignments');
        }
        var value = courseTargetValue(cond);
        if (labels[value]) return labels[value];
        // A stored id is never shown: a section that is gone reads as such.
        return cond.targetKind === 'courseSection' ? DELETED_SECTION : n(cond.targetRef);
    }

    /// One condition as a human phrase for the table's Earned-when cell.
    /// `ctx.esc` escapes HTML, `ctx.sectionNames` maps section id -> name.
    function condPhrase(c, ctx) {
        var meta = ctx.signalMeta[c.signal] || { label: c.signal, unit: '', refField: '' };
        var ref = meta.refField ? n(c[meta.refField]) : '';
        if (meta.refReplacesValue) { return '“' + ctx.esc(ref) + '” passes'; }
        var unit = meta.unit ? (meta.unit === '%' ? '%' : ' ' + meta.unit) : '';
        var phrase = ctx.esc(meta.label) + ' ' + (CMP_LABEL[c.comparator] || c.comparator)
            + ' ' + n(c.value) + unit;
        // A section ref is stored as an opaque id; show the name the author
        // gave it, never the id.
        if (ref) { phrase += ' in “' + ctx.esc(ctx.sectionNames[ref] || ref) + '”'; }
        if (c.gradeFloor != null) { phrase += ' at ' + n(c.gradeFloor) + '%'; }
        if (c.achievementRef) {
            var achName = ctx.achievementName ? ctx.achievementName(c.achievementRef) : c.achievementRef;
            phrase += ' (“' + ctx.esc(achName) + '”)';
        }
        if (c.targetKind && ctx.targetLabel) { phrase += ' in “' + ctx.esc(ctx.targetLabel(c)) + '”'; }
        return phrase;
    }

    function conditionsText(row, ctx) {
        var conds = row.conditions || [];
        if (!conds.length) { return 'always'; }
        var joiner = row.match === 'any' ? ' or ' : ' and ';
        return conds.map(function (c) { return condPhrase(c, ctx); }).join(joiner);
    }

    /// Does this row grant a wardrobe item (docs/achievement-rewards.md, S2)?
    function grantsItem(row) {
        return row.scope === 'individual' && row.rewardType === 'wardrobe';
    }

    /// The Earned-when cell. `ctx.dimLabel` names a record dimension, and
    /// `ctx.itemLabel` a wardrobe item.
    function summary(row, ctx) {
        if (row.scope === 'record') {
            return 'record · ' + ctx.dimLabel(row.recordDimension);
        }
        if (row.scope === 'classWide') {
            return conditionsText(row, ctx) + ' · by ' + n(row.classPercent)
                + '% of class · +' + n(row.points) + (row.points === 1 ? ' pt' : ' pts');
        }
        if (grantsItem(row)) {
            var item = ctx.itemLabel ? ctx.itemLabel(row.rewardItem) : n(row.rewardItem);
            return conditionsText(row, ctx) + ' · ' + ctx.esc(item);
        }
        return conditionsText(row, ctx);
    }

    /// The options a section-reference select offers. "" counts every test in
    /// the suite, including tests in no section, so it reads "Whole suite". A
    /// ref left behind by a deleted section matches no option; without a home
    /// it would render blank and then serialise as "", silently widening the
    /// rule to the whole suite, so it gets a disabled option of its own and
    /// the save refuses it by name.
    function sectionOptions(names, storedRef) {
        var out = [{ value: '', label: 'Whole suite', disabled: false }];
        Object.keys(names).forEach(function (id) {
            out.push({ value: id, label: names[id], disabled: false });
        });
        var stored = n(storedRef);
        if (stored && !names[stored]) {
            out.push({ value: stored, label: 'Deleted section', disabled: true });
        }
        return out;
    }

    /// One condition row's inputs, serialised for the server. A signal either
    /// compares a value, names a reference, or does both (items-covered counts
    /// AND scopes); refReplacesValue distinguishes the second case. The server
    /// names the reference field, so a third ref kind lands in the right one
    /// with no edit here.
    function conditionFromRow(fields, signalMeta) {
        var meta = signalMeta[fields.signal] || {};
        var refText = (fields.refText || '').trim();
        var out = meta.refReplacesValue
            ? { signal: fields.signal, comparator: 'atLeast', value: 1 }
            : {
                signal: fields.signal,
                comparator: fields.comparator,
                value: Number(fields.value || 0)
            };
        if (meta.refField) { out[meta.refField] = refText; }
        return out;
    }

    /// The achievement a Save persists, or the reason it must not.
    /// `form` carries the editor's raw field values; `existing` is the row
    /// being edited (its id survives) or null for a new one.
    function buildAchievement(form, existing) {
        var name = (form.name || '').trim();
        if (!name) { return { ok: false, error: NAME_REQUIRED }; }
        var next = { name: name, scope: form.scope, match: form.match };
        var detail = (form.detail || '').trim();
        if (detail) next.detail = detail;
        if (existing && existing.id) next.id = existing.id;
        if (form.scope === 'record') {
            next.recordDimension = form.recordDimension;
        } else {
            next.conditions = form.conditions || [];
            if (form.scope === 'classWide') {
                next.classPercent = Number(form.classPercent || 0);
                next.points = Number(form.points || 0);
            }
            // Only an individual row may grant an item; every other row
            // keeps its scope's own reward, so it sends none.
            if (form.scope === 'individual' && form.rewardType === 'wardrobe') {
                next.rewardType = 'wardrobe';
                next.rewardItem = form.rewardItem;
            }
        }
        return { ok: true, achievement: next };
    }

    /// The message for a failed PUT: the server's `reason` when the body is
    /// JSON, else a short one-line text body, else a plain next step; capped
    /// for the status line. Never the HTTP status: `ChickadeeUI.fetchJSON`
    /// logs that to the console (UI audit #3424). Kept local, not
    /// `ChickadeeUI.errorMessage`, because the node tests load this core alone.
    function persistErrorMessage(text) {
        var msg = '';
        var isJSON = false;
        try {
            var p = JSON.parse(text);
            isJSON = true;
            if (p && typeof p.reason === 'string') msg = p.reason;
        } catch (_) { /* not JSON */ }
        if (!isJSON && text) {
            var t = String(text).trim();
            if (t.charAt(0) !== '<' && t.indexOf('\n') === -1) msg = t;
        }
        return (msg || 'The change was not saved. Reload the page and try again.').slice(0, 240);
    }

    var api = {
        SCOPE_LABEL: SCOPE_LABEL,
        CMP_LABEL: CMP_LABEL,
        NAME_REQUIRED: NAME_REQUIRED,
        DELETED_SECTION: DELETED_SECTION,
        signalMetaFromOption: signalMetaFromOption,
        signalMetaFromOptions: signalMetaFromOptions,
        isSignalAllowed: isSignalAllowed,
        signalForScope: signalForScope,
        signalLevelsFromOptions: signalLevelsFromOptions,
        isSignalAtLevel: isSignalAtLevel,
        signalForLevel: signalForLevel,
        signalCourseFieldsFromOptions: signalCourseFieldsFromOptions,
        courseTargetValue: courseTargetValue,
        pickedAssignments: pickedAssignments,
        withCourseFields: withCourseFields,
        courseTargetLabel: courseTargetLabel,
        condPhrase: condPhrase,
        conditionsText: conditionsText,
        summary: summary,
        grantsItem: grantsItem,
        sectionOptions: sectionOptions,
        conditionFromRow: conditionFromRow,
        buildAchievement: buildAchievement,
        persistErrorMessage: persistErrorMessage
    };

    var root = typeof window !== 'undefined' ? window : globalThis;
    root.ChickadeeAchievementsCore = api;
    // Node export for the .mjs unit tests.
    if (typeof module === 'object' && module.exports) {
        module.exports = api;
    }
}());
