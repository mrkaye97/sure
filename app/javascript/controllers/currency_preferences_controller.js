import { Controller } from "@hotwired/stimulus";

export default class extends Controller {
  static targets = ["dialog", "checkbox", "selectedCount"];
  static values = {
    baseCurrency: String,
  };

  connect() {
    this.updateSelectedCount();
  }

  open() {
    this.updateSelectedCount();
    this.dialogTarget.showModal();
  }

  selectAll() {
    this.checkboxTargets.forEach((checkbox) => {
      checkbox.checked = true;
    });

    this.updateSelectedCount();
  }

  selectBaseOnly() {
    this.checkboxTargets.forEach((checkbox) => {
      checkbox.checked = checkbox.value === this.baseCurrencyValue;
    });

    this.updateSelectedCount();
  }

  updateSelectedCount() {
    if (!this.hasSelectedCountTarget) return;

    const selectedCount = this.checkboxTargets.filter((checkbox) => checkbox.checked).length;
    this.selectedCountTarget.textContent = `${selectedCount} selected`;
  }

  handleSubmitEnd(event) {
    if (!event.detail.success) return;
    if (!this.dialogTarget.open) return;

    this.dialogTarget.close();
  }
}
