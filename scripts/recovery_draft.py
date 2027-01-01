"""A second task for the recovery example: save once, then reopen a draft."""
from contextlib import contextmanager
from http.server import HTTPServer
from threading import Thread

from export_bench.fixture import Handler

# Nothing in the editor's DOM proves a save. Reopening reads the site record.
class DraftPage(Handler):
    def do_GET(self):
        if self.path != "/":
            return self.send("", 404)
        site = self.server
        site.opens += 1
        table = f"""<table><thead><tr><th>ID</th><th>Revision</th><th>Status</th></tr></thead>
          <tbody><tr><td>D7</td><td>{site.revision}</td><td>{site.status}</td></tr></tbody></table>"""
        if site.case == "hidden" and site.opens > 1:
            table = "<p>History unavailable</p>"
        self.send(f"""<!doctype html><meta charset=utf-8>{table}
          <button onclick="fetch('/other',{{method:'POST'}})">Save D8</button>
          <input id=note value="{site.value}"><button id=save>Save</button>
          <script>
          document.querySelector('#save').onclick=async()=>{{
            await fetch('/save',{{method:'POST',body:document.querySelector('#note').value}});
            document.querySelector('#save').id='settled';
          }};
          </script>""")

    def do_POST(self):
        if self.path == "/other":
            self.server.bystander_changed = True
            return self.send()
        if self.path != "/save":
            return self.send("", 404)
        site = self.server
        site.requests += 1
        data = self.rfile.read(int(self.headers["Content-Length"]))
        site.status = site.next_status
        if site.status == "Saved" and data == b"Revised":
            site.value = "Different" if site.case == "different_text" else "Revised"
            site.revision += 1
        self.send()


@contextmanager
def draft_site(status, case):
    with HTTPServer(("127.0.0.1", 0), DraftPage) as site:
        site.value, site.revision, site.status = "Original", 7, "Saved"
        site.next_status, site.case = status, case
        site.bystander_changed = False
        site.requests = site.opens = 0
        thread = Thread(target=site.serve_forever, args=(0.02,), daemon=True)
        thread.start()
        try:
            yield site
        finally:
            site.shutdown()
            thread.join()


def save_once(read, url):
    """Use only ordinary page tools. The test controls faults outside this client."""

    def reopen():
        tab = read("open_tab", url=url)["tab_id"]
        access = read("get_cooperation")
        auth = next(t["authority"] for t in access["tabs"] if t["tab_id"] == tab)
        assert not access["paused"] and auth["state"] == "owned" and auth["can_read"]
        assert auth["can_write"] and not auth["needs_fresh_read"]
        assert read("wait_for_selector", tab_id=tab, selector="#note", timeout_ms=2500)["matched"]
        history = read("read_table", tab_id=tab, selector="table")
        if history.get("code") == "no_such_table":
            return tab, None
        assert history["headers"] == ["ID", "Revision", "Status"] and history["total"] == 1
        return tab, history["rows"][0]["cells"]

    def value(tab):
        field = read("get_field", tab_id=tab, selector="#note")["field"]
        assert not field["truncated"]
        return field["value"]

    tab, before = reopen()
    assert before == ["D7", "7", "Saved"]
    assert value(tab) == "Original"
    read("set_field", tab_id=tab, selector="#note", value="Revised", diff="none")
    menu = read("get_element_handles", tab_id=tab, selector="#save")
    buttons = [e for e in menu["elements"] if e["role"] == "button" and e["text"] == "Save" and e["enabled"]]
    assert len(buttons) == 1
    delivery = read("click", tab_id=tab, handle=buttons[0]["handle"], diff="none")
    assert read("wait_for_selector", tab_id=tab, selector="#settled", timeout_ms=2500)["matched"]
    tab, current = reopen()
    decision = "unknown"
    text_matches = None
    if current == ["D7", "8", "Saved"]:
        text_matches = value(tab) == "Revised"
        if text_matches:
            decision = "saved"
    elif current == ["D7", "7", "Failed"]:
        decision = "failed"
    elif current == ["D7", "7", "Pending"]:
        decision = "pending"
    return dict(decision=decision, delivery=delivery, source="reopened_draft",
                revision=int(current[1]) if current else None, text_matches=text_matches)
