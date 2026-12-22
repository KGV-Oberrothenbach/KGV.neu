declare module "exceljs/dist/exceljs.min.js" {
  import type ExcelJS from "exceljs";
  const excel: { Workbook: typeof ExcelJS.Workbook };
  export default excel;
}
