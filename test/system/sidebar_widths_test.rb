require "application_system_test_case"

# The head script applies the stored sidebar width before the first paint,
# and sidebar_resize_controller applies them again once it connects; wherever
# the two disagree, the sidebar visibly jumps after the page appears.
class SidebarWidthsTest < ApplicationSystemTestCase
  setup do
    sign_in users(:family_admin)
  end

  test "the width applied before the first paint is the one the resize controller keeps" do
    page.driver.browser.manage.window.resize_to(1024, 900)
    visit root_path
    page.execute_script(%(localStorage.setItem("sure.sidebarWidth.left", "480")))

    visit root_path

    assert_equal "480px", kept_width
    assert_equal "480px", before_paint_width
  ensure
    page.execute_script(%(localStorage.removeItem("sure.sidebarWidth.left")))
  end

  test "a visit after a resize keeps the sidebar at its new width instead of sliding back to it" do
    page.driver.browser.manage.window.resize_to(1500, 1000)
    visit root_path
    find("[data-action*='sidebar-resize#key']").send_keys(:arrow_left, :arrow_left, :arrow_left)
    resized = page.evaluate_script(%(Math.round(document.querySelector("[data-app-layout-target='leftSidebar']").getBoundingClientRect().width)))
    assert_equal 320 - 3 * 16, resized
    assert_equal "#{resized}px", page.evaluate_script(%(getComputedStyle(document.documentElement).getPropertyValue("--left-sidebar-width").trim())),
      "a page swapped in by a visit reads the width from <html> until the resize controller connects"
    assert_equal "width", page.evaluate_script(%(getComputedStyle(document.querySelector("[data-app-layout-target='leftSidebar']")).transitionProperty)),
      "only opening and closing animate; a width set by a resize or a visit applies at once"
    find("#sidebar-scroll details", match: :first).find("summary").click

    # Every frame from the click until 600 ms after the destination rendered,
    # however long the visit takes; <html> (which a visit keeps) is marked
    # when sampling is done, so the test waits for that rather than sleeping.
    page.execute_script(<<~JS)
      window.sidebarWidths = []
      let renderedAt = null
      document.addEventListener("turbo:render", () => { renderedAt = performance.now() }, { once: true })
      const sample = (now) => {
        const width = Math.round(document.querySelector("[data-app-layout-target='leftSidebar']").getBoundingClientRect().width)
        window.sidebarWidths.push({ width: width, afterRender: renderedAt !== null })
        if (renderedAt === null || now - renderedAt < 600) requestAnimationFrame(sample)
        else document.documentElement.dataset.sidebarSampled = "true"
      }
      requestAnimationFrame(sample)
    JS
    find("#sidebar-scroll details[open] a[href^='/accounts/']", match: :first).click
    assert_selector "#sidebar-scroll a[data-active-account]"
    assert_selector "html[data-sidebar-sampled]", visible: :all, wait: 10

    samples = page.evaluate_script("window.sidebarWidths")
    assert samples.any? { |sample| sample["afterRender"] }, "no frame of the destination page was sampled"
    assert_equal [ resized ], samples.map { |sample| sample["width"] }.uniq, "the sidebar changed width across the visit"
  ensure
    page.execute_script(%(localStorage.removeItem("sure.sidebarWidth.left")))
  end

  private
    # The width the inline head script sets before the first paint. Reading
    # them off <html> afterwards would see what sidebar_resize_controller
    # wrote there once it connected, so the page's own script is run again
    # against a stand-in document: same viewport, same stored width.
    def before_paint_width
      page.evaluate_script(<<~JS)
        (() => {
          const script = Array.from(document.head.querySelectorAll("script")).find((s) => s.textContent.includes("sure.sidebarWidth."))
          const set = {}
          new Function("document", script.textContent)({ documentElement: { style: { setProperty: (name, value) => { set[name] = value } } } })
          return set["--left-sidebar-width"]
        })()
      JS
    end

    # What sidebar_resize_controller applied once it connected.
    def kept_width
      assert_selector "[data-controller~='sidebar-resize'][style*='--left-sidebar-width']", visible: :all
      page.evaluate_script(%(document.querySelector("[data-controller~='sidebar-resize']").style.getPropertyValue("--left-sidebar-width")))
    end
end
