/**
 * Created by michael on 18.01.24.
 */

public class ChatGPTService {
	private static final String API_KEY = ''; // Replace with your actual API key
	private static final String ENDPOINT_URL = 'https://api.openai.com/v1/chat/completions';

	public static String generateResponse(String requestMessage) {
		Http http = new Http();
		HttpRequest request = new HttpRequest();
		request.setEndpoint(ENDPOINT_URL);
		request.setMethod('POST');
		request.setTimeout(12000);
		request.setHeader('Content-Type', 'application/json');
		request.setHeader('Authorization', 'Bearer ' + API_KEY);

		String prompt = 'You are a helpful assistant.\nUser: ' + requestMessage + '\nAssistant:';
		System.debug(prompt);

		Map<String, Object> promptBody = new Map<String, Object>();
		promptBody.put('role', 'user');
		promptBody.put('content', requestMessage);

		List<Object> lstPrompts = new List<Object>();
		lstPrompts.add(promptBody);

		Map<String, Object> requestBody = new Map<String, Object>();
		requestBody.put('messages', lstPrompts);
		requestBody.put('model', 'gpt-3.5-turbo');

		request.setBody(JSON.serialize(requestBody));
		System.debug('Request Body: ' + request.getBody());

		HttpResponse response = http.send(request);

		if (response.getStatusCode() == 200) {
			System.debug(response.getBody());
			Map<String, Object> responseBody = (Map<String, Object>)JSON.deserializeUntyped(response.getBody());
			List<Object> choices = (List<Object>)responseBody.get('choices');
			if (choices.size() > 0) {
				Map<String, Object> choice = (Map<String, Object>)choices.get(0);
				Map<String,Object> mpMessages = (Map<String,Object>)choice.get('message');

				String responseText = (String)mpMessages.get('content');

				responseText = responseText != null ? responseText.trim() : '';
				System.debug('Response Text: ' + responseText);
				return responseText;
			}
		} else {
			System.debug('Error: ' + response.getStatusCode() + ' ' + response.getStatus());
			throw new ChatGPTException('Error: Unable to generate response from ChatGPT.');
		}

		return '';
	}

	public class ChatGPTException extends Exception {}

}