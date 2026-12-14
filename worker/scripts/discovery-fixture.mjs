// Local test double for the OpenAI-compatible streaming endpoint. No production credentials.
import http from 'node:http';
http.createServer(async (req, res) => {
  let data = '';
  for await(const part of req) data+=part;
  const messages = JSON.parse(data).messages;
  const planning = messages[0]?.content.includes('个人空间');
  const content = planning
    ? JSON.stringify({name:'一日漫游',kind:'行程',items:[{title:'逛书店',minutes:45},{title:'散步',minutes:30}]})
    : 'Discovery fixture';
  res.writeHead(200,{'Content-Type':'text/event-stream'});
  res.end('data: '+JSON.stringify({choices:[{index:0,delta:{role:'assistant',content},finish_reason:'stop'}]})+'\n\ndata: [DONE]\n\n');
}).listen(18883,'127.0.0.1');

