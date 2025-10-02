import 'package:http/http.dart' as http; //or other necessary import here

void main() async {
  final url = 'https://external.site.com/path/file.ext';
//does not work: it is transformed in http request
  try {
    Uri request = Uri.parse('https://www.myapp.info/api/validate/?url=$url');
    print("validate request " + request.toString());
    final response = await http.get(request, headers: {
      'Content-Type': 'application/json',
    });
  } catch (e) {
    print(e);
  }
  try {
    Uri request =
        Uri.parse('https://www.myapp.info/api/validate/fake_file.txt?url=$url');
    print("validate request " + request.toString());
    final response = await http.get(request, headers: {
      'Content-Type': 'application/json',
    });
  } catch (e) {
    print(e);
  }
}
