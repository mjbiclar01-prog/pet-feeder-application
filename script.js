const foodButton = document.querySelector(".food-button");
const waterButton = document.querySelector(".water-button");
const foodProgress = document.querySelector(".food-progress");
const waterProgress = document.querySelector(".water-progress");
const foodIndicator = document.querySelector(".food-indicator");
const waterIndicator = document.querySelector(".water-indicator");
const toast = document.querySelector(".toast");

const settingsModal = document.querySelector("#settings-modal");
const scheduleModal = document.querySelector("#schedule-modal");
const infoModal = document.querySelector("#info-modal");

let toastTimer;

function showToast(message) {
  toast.textContent = message;
  toast.classList.add("is-visible");
  window.clearTimeout(toastTimer);
  toastTimer = window.setTimeout(() => toast.classList.remove("is-visible"), 2200);
}

function setGauge(type, value) {
  const percent = Number(value);
  const progress = document.querySelector(`.${type}-progress`);
  const indicator = document.querySelector(`.${type}-indicator`);
  const valueLabel = document.querySelector(`.${type}-value`);
  const gauge = progress.closest(".gauge");
  const radians = Math.PI - (percent / 100) * Math.PI;
  const x = 100 + 76 * Math.cos(radians);
  const y = 110 - 76 * Math.sin(radians);

  progress.style.strokeDashoffset = String(238.76 * (1 - percent / 100));
  indicator.setAttribute("cx", x.toFixed(2));
  indicator.setAttribute("cy", y.toFixed(2));
  valueLabel.innerHTML = `${percent}<span>%</span>`;
  gauge.setAttribute("aria-label", `${type === "food" ? "Food" : "Water"} level ${percent} percent`);

  const rangeValue = document.querySelector(`#${type}-range-value`);
  if (rangeValue) rangeValue.textContent = `${percent}%`;
}

function toggleDispenser(button, name) {
  const isOn = button.getAttribute("aria-pressed") !== "true";
  button.setAttribute("aria-pressed", String(isOn));
  button.classList.toggle("is-on", isOn);
  button.textContent = isOn ? "ON" : "OFF";
  showToast(`${name} dispensing ${isOn ? "started" : "stopped"}`);
}

function formatTime(time) {
  const [hours, minutes] = time.split(":").map(Number);
  const suffix = hours >= 12 ? "PM" : "AM";
  const hour12 = hours % 12 || 12;
  return `${String(hour12).padStart(2, "0")}:${String(minutes).padStart(2, "0")}${suffix}`;
}

setGauge("food", 0);
setGauge("water", 0);

foodButton.addEventListener("click", () => toggleDispenser(foodButton, "Food"));
waterButton.addEventListener("click", () => toggleDispenser(waterButton, "Water"));

document.querySelector(".settings-button").addEventListener("click", () => settingsModal.showModal());
document.querySelector(".schedule-time").addEventListener("click", () => scheduleModal.showModal());
document.querySelector(".info-button").addEventListener("click", () => infoModal.showModal());

document.querySelector(".notification-button").addEventListener("click", (event) => {
  const button = event.currentTarget;
  const isEnabled = button.getAttribute("aria-pressed") !== "true";
  button.setAttribute("aria-pressed", String(isEnabled));
  button.classList.toggle("notifications-off", !isEnabled);
  showToast(`Notifications ${isEnabled ? "enabled" : "muted"}`);
});

document.querySelector(".back-button").addEventListener("click", () => {
  if (window.history.length > 1) {
    window.history.back();
  } else {
    showToast("You’re on the feeder dashboard");
  }
});

document.querySelector("#food-level").addEventListener("input", (event) => {
  setGauge("food", event.currentTarget.value);
});

document.querySelector("#water-level").addEventListener("input", (event) => {
  setGauge("water", event.currentTarget.value);
});

document.querySelector("#schedule-form").addEventListener("submit", (event) => {
  if (event.submitter && event.submitter.classList.contains("close-button")) return;
  const timeInput = document.querySelector("#schedule-input");
  if (!timeInput.value) {
    event.preventDefault();
    timeInput.reportValidity();
    return;
  }
  document.querySelector("#schedule-display").textContent = formatTime(timeInput.value);
  showToast("Daily feeding time updated");
});

document.querySelectorAll("dialog").forEach((dialog) => {
  dialog.addEventListener("click", (event) => {
    if (event.target === dialog) dialog.close();
  });
});
