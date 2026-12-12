'use strict';

const acorn = require('acorn');

const visibleFields = new Set(['label', 'title', 'message', 'detail', 'placeholder', 'tooltip', 'toolTip', 'description']);
const staticPages = new Set(['loadingOverlay', 'provisionSplash', 'wizardHtml', 'deviceChooser', 'cablev2', 'disconnectedPage', 'sshPrompts', 'webauthn', 'webviewPopupSecurity']);

function walk(node, visit, parent) {
    visit(node, parent);
    for (const value of Object.values(node)) {
        if (Array.isArray(value)) {
            for (const item of value) if (item?.type) walk(item, visit, node);
        } else if (value?.type) walk(value, visit, node);
    }
}

function htmlContent(html, translate) {
    const safe = str => str.replace(/[<>&"'`$\\]/g, c => `&#${c.charCodeAt(0)};`);
    const translated = original => {
        const key = original.trim();
        const output = translate(key);
        if (output === key) return original;
        return original.replace(key, () => safe(output));
    };
    return html.replace(/<script\b[\s\S]*?<\/script\s*>|<style\b[\s\S]*?<\/style\s*>|<!--[\s\S]*?-->|<[^>]*>|[^<]+/gi, token => {
        if (/^<(?:script|style|!--)/i.test(token)) return token;
        if (token.startsWith('<')) {
            return token.replace(/\b(?:title|placeholder|aria-label|alt)\s*=\s*(["'])(.*?)\1/gi,
                (whole, quote, value) => whole.replace(quote + value + quote, () => quote + translated(value) + quote));
        }
        return translated(token);
    });
}

function patchVisibleLiterals(source, name, translate) {
    const ast = acorn.parse(source, {ecmaVersion:'latest'});
    const edits = [];
    const htmlPage = staticPages.has(name);
    const editString = node => {
        if (!node) return;
        if (node.type === 'ConditionalExpression') {
            editString(node.consequent);
            editString(node.alternate);
            return;
        }
        if (node.type !== 'Literal' || typeof node.value !== 'string') return;
        const value = translate(node.value);
        if (value !== node.value) edits.push([node.start,node.end,JSON.stringify(value)]);
    };
    walk(ast, (node, parent) => {
        if (node.type === 'Property' && !node.computed && parent?.type === 'ObjectExpression') {
            const key = node.key.name ?? node.key.value;
            if (visibleFields.has(key)) editString(node.value);
            if (key === 'buttons' && node.value.type === 'ArrayExpression') node.value.elements.forEach(editString);
        }
        if (node.type === 'TemplateLiteral' && htmlPage && /<!doctype html|<html[\s>]/i.test(node.quasis[0]?.value.raw ?? '')) {
            for (let i = 0; i < node.quasis.length; i++) {
                const chunk = node.quasis[i];
                const value = htmlContent(chunk.value.raw, translate);
                if (value !== chunk.value.raw) edits.push([chunk.start,chunk.end,value]);
            }
        }
        if (node.type === 'ReturnStatement' && ['sshPrompts','disconnectedPage'].includes(name)) editString(node.argument);
        if (node.type === 'CallExpression' && ['setToolTip','showErrorBox'].includes(node.callee.property?.name)) node.arguments.forEach(editString);
    });
    edits.sort((a,b) => b[0]-a[0]);
    for (const [start,end,value] of edits) source = source.slice(0,start) + value + source.slice(end);
    return {source, replaced: edits.length};
}

module.exports = {patchVisibleLiterals};
