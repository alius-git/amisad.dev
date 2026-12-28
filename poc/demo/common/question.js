// LICENSEURI https://yuruna.link/license
// Copyright (c) 2026-2027 by Alisson Sol et al.
// GUID: 42e731cf-7f5a-44a7-8525-0c555d9d6598
// The numbered question of the demo consoles. A reset deletes saved data, thus
// Yes counts only when the operator also types CONFIRM.
//
// amis_ad_question.ask(text) gives a promise with true only for a confirmed Yes.
// The keys are 1 (Yes) and 2 (No), and Escape is No. No has the focus first.
//
// The data-view pages must operate in Safari 13.1, which has no dialog element.
// This script keeps the focus in the question and sets the necessary roles.

"use strict";

var amis_ad_question = (function () {
  var WORD = "CONFIRM";
  var open = false;

  // --- REGION: Elements
  function part(parent, tag, style, text) {
    var element = document.createElement(tag);
    element.style.cssText = style;
    if (text) element.textContent = text;
    parent.appendChild(element);
    return element;
  }

  // --- REGION: ask
  function ask(text) {
    // The operator can answer only the question on the screen.
    if (open) return Promise.resolve(false);
    open = true;
    var opener = document.activeElement;
    var button = "min-height:44px;min-width:6rem;margin:0 .5rem 0 0;padding:0 1rem;border:1px solid #22283a;" +
      "border-radius:4px;background:#2b3a67;color:#fff;font:inherit;";

    var cover = part(document.body, "div", "position:fixed;top:0;right:0;bottom:0;left:0;z-index:1000;display:flex;" +
      "align-items:center;justify-content:center;padding:1rem;background:rgba(0,0,0,.6);");
    var box = part(cover, "div", "box-sizing:border-box;width:32rem;max-width:100%;max-height:100%;overflow-y:auto;" +
      "padding:1rem;border-radius:8px;background:#fff;color:#22283a;line-height:1.5;");
    box.setAttribute("role", "dialog");
    box.setAttribute("aria-modal", "true");
    box.setAttribute("aria-labelledby", "question-text");
    part(box, "p", "margin:0 0 1rem;white-space:pre-line;", text).id = "question-text";

    var row = part(box, "div", "margin:0 0 1rem;");
    row.hidden = true;
    var label = part(row, "label", "display:block;", "To confirm, type " + WORD + ".");
    label.htmlFor = "question-word";
    var word = part(row, "input", "box-sizing:border-box;width:100%;min-height:44px;padding:0 .5rem;font-size:1rem;" +
      "border:1px solid #22283a;border-radius:4px;background:#fff;color:#22283a;");
    word.id = "question-word";
    word.type = "text";
    word.setAttribute("autocomplete", "off");
    word.setAttribute("autocapitalize", "off");
    var problem = part(row, "p", "margin:.25rem 0 0;font-weight:600;");
    problem.id = "question-problem";
    problem.setAttribute("role", "alert");

    var yes = part(box, "button", button, "1 Yes");
    var no = part(box, "button", button, "2 No");
    yes.type = no.type = "button";

    return new Promise(function (resolve) {
      function answer(value) {
        open = false;
        document.removeEventListener("keydown", onKey, true);
        document.body.removeChild(cover);
        if (opener && opener.focus) opener.focus();
        resolve(value);
      }
      function chooseYes() {
        if (row.hidden) {
          row.hidden = false;
          word.focus();
        } else if (word.value.trim() === WORD) {
          answer(true);
        } else {
          problem.textContent = "The text is not " + WORD + ". Type " + WORD + ", or select 2.";
          word.setAttribute("aria-invalid", "true");
          word.setAttribute("aria-describedby", problem.id);
          word.focus();
        }
      }
      function onKey(event) {
        // The keys of the page must not operate behind the question.
        event.stopPropagation();
        if (event.isComposing || event.keyCode === 229) return;
        var typing = event.target === word;
        if (event.key === "Tab") {
          var stops = row.hidden ? [yes, no] : [word, yes, no];
          var next = stops.indexOf(document.activeElement) + (event.shiftKey ? -1 : 1);
          event.preventDefault();
          stops[(next + stops.length) % stops.length].focus();
        } else if (event.key === "Escape") {
          event.preventDefault();
          answer(false);
        } else if (typing ? event.key === "Enter" : event.key === "1" && !event.ctrlKey && !event.metaKey && !event.altKey) {
          event.preventDefault();
          chooseYes();
        } else if (!typing && event.key === "2" && !event.ctrlKey && !event.metaKey && !event.altKey) {
          event.preventDefault();
          answer(false);
        }
      }
      yes.onclick = chooseYes;
      no.onclick = function () { answer(false); };
      document.addEventListener("keydown", onKey, true);
      no.focus();
    });
  }

  return { ask: ask };
})();
