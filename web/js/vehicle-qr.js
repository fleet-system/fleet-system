// باركود (QR) لكل سيارة (1.45): يفتح صفحة السيارة المستقلة car.html بعد تسجيل الدخول.
// الرابط يحمل المعرّف الداخلي الثابت للسيارة فقط (لا لوحة ولا بيانات حساسة)، والتوليد محلي في المتصفح بدون خدمة خارجية.
import qrcode from '../vendor/qrcode-generator-1.4.4.js';

export function vehicleUrl(id, base = location.origin) {
  return `${base}/car.html?v=${id}`;
}
export function vehicleQr(id, base) {
  const q = qrcode(0, 'M'); q.addData(vehicleUrl(id, base)); q.make();
  return q.createDataURL(5, 2);
}
